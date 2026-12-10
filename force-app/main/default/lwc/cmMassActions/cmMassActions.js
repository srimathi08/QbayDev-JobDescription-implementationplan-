import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { updateRecord } from 'lightning/uiRecordApi';
import { getObjectInfo, getPicklistValues } from 'lightning/uiObjectInfoApi';

const MASTER_RT = '012000000000000AAA';
/** the picklist offered as "Change status" per object (none for objects not listed) */
const STATUS_FIELD = { Lead: 'Status', Opportunity: 'StageName', Case: 'Status' };
const CHUNK = 10;

function errorText(e) {
    if (!e) return 'Unknown error';
    if (e.body && e.body.message) return e.body.message;
    if (e.body && e.body.output && e.body.output.errors && e.body.output.errors.length) return e.body.output.errors[0].message;
    return e.message || String(e);
}

/**
 * Part 1 (10-12-2026): mass actions on the selected rows, like the standard list view.
 * Change owner (any object with an owner) and change status / stage (Lead Status, Opportunity Stage, Case Status).
 * Saves through Lightning Data Service record by record, so validation rules, triggers and access apply;
 * the result says how many were updated and the first error.
 * Events: done (the parent reloads its list).
 */
export default class CmMassActions extends LightningElement {
    @api objectApiName;
    @api selectedIds = [];

    mode; // owner | status
    ownerId;
    statusValue;
    saving = false;

    @wire(getObjectInfo, { objectApiName: '$objectApiName' })
    objectInfo;

    get statusField() {
        return STATUS_FIELD[this.objectApiName];
    }
    get statusFieldPath() {
        return this.statusField ? this.objectApiName + '.' + this.statusField : undefined;
    }
    get rtId() {
        const d = this.objectInfo && this.objectInfo.data;
        return this.statusField && d ? d.defaultRecordTypeId || MASTER_RT : undefined;
    }
    @wire(getPicklistValues, { recordTypeId: '$rtId', fieldApiName: '$statusFieldPath' })
    statusValues;

    get statusOptions() {
        return this.statusValues && this.statusValues.data ? this.statusValues.data.values.map((v) => ({ label: v.label, value: v.value })) : [];
    }
    get statusLabel() {
        const d = this.objectInfo && this.objectInfo.data;
        const f = d && this.statusField ? d.fields[this.statusField] : undefined;
        return f ? f.label : 'Status';
    }
    get canOwner() {
        const d = this.objectInfo && this.objectInfo.data;
        return !!(d && d.fields.OwnerId && d.fields.OwnerId.updateable);
    }
    get canStatus() {
        return this.statusOptions.length > 0;
    }
    get count() {
        return (this.selectedIds || []).length;
    }
    get countText() {
        return this.count + ' selected';
    }
    get isOwner() {
        return this.mode === 'owner';
    }
    get isStatus() {
        return this.mode === 'status';
    }
    get applyDisabled() {
        return this.saving || (this.isOwner && !this.ownerId) || (this.isStatus && !this.statusValue);
    }
    get changeStatusLabel() {
        return 'Change ' + this.statusLabel.toLowerCase();
    }
    pickOwner() {
        this.mode = 'owner';
    }
    pickStatus() {
        this.mode = 'status';
    }
    cancel() {
        this.mode = undefined;
        this.ownerId = undefined;
        this.statusValue = undefined;
    }
    handleOwner(event) {
        this.ownerId = event.detail.recordId;
    }
    handleStatus(event) {
        this.statusValue = event.detail.value;
    }

    async apply() {
        const ids = [...(this.selectedIds || [])];
        if (!ids.length) return;
        const field = this.isOwner ? 'OwnerId' : this.statusField;
        const value = this.isOwner ? this.ownerId : this.statusValue;
        this.saving = true;
        let ok = 0;
        const errors = [];
        try {
            for (let i = 0; i < ids.length; i += CHUNK) {
                // eslint-disable-next-line no-await-in-loop
                const results = await Promise.allSettled(ids.slice(i, i + CHUNK).map((Id) => updateRecord({ fields: { Id, [field]: value } })));
                results.forEach((r) => {
                    if (r.status === 'fulfilled') ok++;
                    else errors.push(errorText(r.reason));
                });
            }
        } finally {
            this.saving = false;
        }
        if (errors.length) {
            this.toast(ok + ' updated, ' + errors.length + ' not updated', errors[0], ok ? 'warning' : 'error');
        } else {
            this.toast('Updated', ok + (ok === 1 ? ' record' : ' records') + ' updated.', 'success');
        }
        this.cancel();
        this.dispatchEvent(new CustomEvent('done'));
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
