import { LightningElement, api, wire } from 'lwc';
import { getRecord } from 'lightning/uiRecordApi';
import { getLayout } from 'lightning/uiLayoutApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

const MASTER_RT = '012000000000000AAA';

/**
 * CM-F1b: the record's Full page layout, read-only, with an Edit button.
 * Edit shows the edit layout of the record's own record type WITHOUT the Record Type field,
 * so clearing or changing it can no longer fail with the "RecordTypeId" error.
 * Events: saved {recordId}.
 */
export default class CmLayoutEdit extends LightningElement {
    @api recordId;
    @api objectApiName;
    @api columns = 2;
    @api readOnly = false;

    editing = false;
    saving = false;

    @wire(getRecord, { recordId: '$recordId', layoutTypes: ['Compact'], modes: ['View'] })
    rec;

    get rtId() {
        const d = this.rec && this.rec.data;
        return d ? d.recordTypeId || MASTER_RT : undefined;
    }
    get layoutObject() {
        return this.editing ? this.objectApiName : undefined;
    }

    @wire(getLayout, { objectApiName: '$layoutObject', layoutType: 'Full', mode: 'Edit', recordTypeId: '$rtId' })
    layout;

    get canEdit() {
        return !this.readOnly && !this.editing;
    }
    get loading() {
        return !this.layout || (!this.layout.data && !this.layout.error);
    }
    get sections() {
        const d = this.layout && this.layout.data;
        if (!d) return this.layout && this.layout.error ? [{ key: 's0', heading: '', fields: [{ key: 'Name', name: 'Name' }] }] : [];
        const seen = new Set();
        return (d.sections || [])
            .map((s, i) => {
                const fields = [];
                (s.layoutRows || []).forEach((row) =>
                    (row.layoutItems || []).forEach((item) => {
                        if (!item.editableForUpdate) return;
                        (item.layoutComponents || []).forEach((c) => {
                            if (c.componentType !== 'Field' || !c.apiName || c.apiName === 'RecordTypeId' || seen.has(c.apiName)) return;
                            seen.add(c.apiName);
                            fields.push({ key: c.apiName, name: c.apiName });
                        });
                    })
                );
                return { key: 's' + i, heading: s.useHeading ? s.heading : '', fields };
            })
            .filter((s) => s.fields.length > 0);
    }
    get editKey() {
        return [{ key: this.recordId + ':' + this.rtId }];
    }

    startEdit() {
        this.editing = true;
    }
    cancelEdit() {
        this.editing = false;
        this.saving = false;
    }
    handleSubmit() {
        this.saving = true;
    }
    handleError() {
        this.saving = false;
    }
    handleSuccess() {
        this.editing = false;
        this.saving = false;
        this.dispatchEvent(new ShowToastEvent({ title: 'Saved', message: 'Your changes to this record were saved.', variant: 'success' }));
        this.dispatchEvent(new CustomEvent('saved', { detail: { recordId: this.recordId } }));
    }
}