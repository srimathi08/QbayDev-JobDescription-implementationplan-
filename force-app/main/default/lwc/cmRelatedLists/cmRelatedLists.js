import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { encodeDefaultFieldValues } from 'lightning/pageReferenceUtils';
import { getRecord } from 'lightning/uiRecordApi';
import { getRelatedListsInfo, getRelatedListInfoBatch, getRelatedListRecordsBatch } from 'lightning/uiRelatedListApi';

const MASTER_RT = '012000000000000AAA';
const MAX_LISTS = 12;
const ROWS = 5;
/** shown in the drawer's own Activity and Chatter tabs, or not supported by the related list API */
const SKIP = new Set(['OpenActivities', 'ActivityHistories', 'Histories', 'Feeds', 'CombinedAttachments', 'AttachedContentNotes', 'ProcessSteps']);

function cell(rec, path) {
    let node = rec;
    const parts = path.split('.');
    for (let i = 0; i < parts.length; i++) {
        const f = node && node.fields ? node.fields[parts[i]] : undefined;
        if (!f) return '';
        if (i === parts.length - 1) return f.displayValue !== null && f.displayValue !== undefined ? f.displayValue : f.value;
        node = f.value;
    }
    return '';
}
function errorText(e) {
    if (!e) return '';
    if (Array.isArray(e.body) && e.body.length) return e.body[0].message;
    if (e.body && e.body.message) return e.body.message;
    return e.message || String(e);
}

/**
 * Part 1 (10-12-2026): the related lists of a record as they are set on its page layout (UI API related lists),
 * so an admin adds, removes or reorders a related list or its columns in the page layout, with no code change.
 * Each list shows its first 5 rows with the layout's columns, the total, "View all" (the standard related list page)
 * and "New" (pre-filled with this record), when the user may create that object.
 */
export default class CmRelatedLists extends NavigationMixin(LightningElement) {
    @api recordId;
    @api objectApiName;

    get idField() {
        return this.objectApiName ? [this.objectApiName + '.Id'] : undefined;
    }
    @wire(getRecord, { recordId: '$recordId', fields: '$idField' })
    record;

    get recordTypeId() {
        const d = this.record && this.record.data;
        if (!d) return undefined;
        return d.recordTypeId || MASTER_RT;
    }

    @wire(getRelatedListsInfo, { parentObjectApiName: '$objectApiName', recordTypeId: '$recordTypeId' })
    lists;

    get listIds() {
        const d = this.lists && this.lists.data;
        if (!d) return undefined;
        const ids = (d.relatedLists || []).map((l) => l.relatedListId).filter((id) => id && !SKIP.has(id)).slice(0, MAX_LISTS);
        return ids.length ? ids : undefined;
    }

    @wire(getRelatedListInfoBatch, { parentObjectApiName: '$objectApiName', relatedListNames: '$listIds', recordTypeId: '$recordTypeId' })
    infos;

    get okInfos() {
        const d = this.infos && this.infos.data;
        if (!d) return [];
        return (d.results || []).filter((r) => r.statusCode === 200 && r.result).map((r) => r.result);
    }
    get params() {
        const infos = this.okInfos;
        if (!infos.length) return undefined;
        return infos.map((i) => {
            const obj = i.listReference ? i.listReference.objectApiName : undefined;
            const cols = (i.displayColumns || []).slice(0, 4);
            return {
                relatedListId: i.listReference ? i.listReference.relatedListId : i.relatedListId,
                fields: cols.map((c) => obj + '.' + c.fieldApiName),
                pageSize: ROWS
            };
        });
    }

    @wire(getRelatedListRecordsBatch, { parentRecordId: '$recordId', relatedListParameters: '$params' })
    records;

    get loading() {
        const waiting = (w) => !w || (!w.data && !w.error);
        if (this.record && this.record.error) return false;
        if (waiting(this.record) || waiting(this.lists)) return true;
        if (this.listIds && waiting(this.infos)) return true;
        return !!this.params && waiting(this.records);
    }
    get errorMessage() {
        const w = [this.record, this.lists, this.infos].find((x) => x && x.error);
        return w ? errorText(w.error) : '';
    }
    get sections() {
        const recs = this.records && this.records.data ? this.records.data.results || [] : [];
        return this.okInfos.map((info, idx) => {
            const ref = info.listReference || {};
            const relId = ref.relatedListId || info.relatedListId;
            const cols = (info.displayColumns || []).slice(0, 4);
            const res = recs[idx] && recs[idx].statusCode === 200 ? recs[idx].result : undefined;
            const rows = res
                ? (res.records || []).map((r) => {
                    const values = cols.map((c) => ({ key: c.fieldApiName, label: c.label, value: cell(r, c.fieldApiName) })).filter((v) => v.value !== '' && v.value !== null);
                    const title = values.length ? values[0].value : r.id;
                    return { id: r.id, title, details: values.slice(1).map((v) => v.label + ': ' + v.value).join(' · ') };
                })
                : [];
            const total = res ? res.count : undefined;
            return {
                key: relId,
                relId,
                label: info.label,
                objectApiName: ref.objectApiName,
                fieldApiName: info.fieldApiName,
                countText: total === undefined ? '' : total > ROWS ? ROWS + ' of ' + total + (res.nextPageToken ? '+' : '') : String(total),
                rows,
                empty: !!res && rows.length === 0,
                canNew: !!(info.createable && info.fieldApiName && ref.objectApiName)
            };
        });
    }
    get hasSections() {
        return this.sections.length > 0;
    }
    get isEmpty() {
        return !this.loading && !this.errorMessage && !this.hasSections;
    }
    openRow(event) {
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId: event.currentTarget.dataset.id, actionName: 'view' } });
    }
    viewAll(event) {
        this[NavigationMixin.Navigate]({
            type: 'standard__recordRelationshipPage',
            attributes: { recordId: this.recordId, objectApiName: this.objectApiName, relationshipApiName: event.currentTarget.dataset.rel, actionName: 'view' }
        });
    }
    newRelated(event) {
        const s = this.sections.find((x) => x.key === event.currentTarget.dataset.rel);
        if (!s) return;
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: s.objectApiName, actionName: 'new' },
            state: { defaultFieldValues: encodeDefaultFieldValues({ [s.fieldApiName]: this.recordId }), navigationLocation: 'RELATED_LIST' }
        });
    }
}
