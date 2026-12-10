import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import { getObjectInfo } from 'lightning/uiObjectInfoApi';
import { updateRecord } from 'lightning/uiRecordApi';
import { getListInfoByName, getListRecordsByName, getListPreferences, updateListPreferences } from 'lightning/uiListsApi';

const PAGE_SIZE = 50;
const FIRST_PAGE = '0';
/** field types that can be edited in the table (others open the record) */
const EDIT_TYPES = {
    String: 'text',
    Email: 'email',
    Phone: 'phone',
    Url: 'url',
    TextArea: 'text',
    Double: 'number',
    Int: 'number',
    Currency: 'currency',
    Percent: 'percent',
    Date: 'date-local',
    Boolean: 'boolean'
};
/**
 * custom list buttons of the standard list that act on the selected rows (Setup > Object > Buttons, Links and
 * Actions, Display Type "List Button"). {ids} is replaced by the selected record ids, comma separated.
 */
const LIST_BUTTONS = {
    Account: [{ name: 'Generate_Search_Resume', label: 'Generate Search Resume', url: '/flow/New_Generate_Resume_Prompt?recordIds={ids}' }]
};

function errorText(e) {
    if (!e) return '';
    if (Array.isArray(e.body) && e.body.length) return e.body[0].message;
    if (e.body && e.body.message) return e.body.message;
    if (e.body && e.body.output && e.body.output.errors && e.body.output.errors.length) return e.body.output.errors[0].message;
    return e.message || String(e);
}
/** value of a column path such as "Status" or "Owner.Alias" in a UI API record (display value first) */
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
function raw(rec, path) {
    const f = rec && rec.fields ? rec.fields[path] : undefined;
    return f ? f.value : null;
}
function key(path) {
    return path.replace(/\./g, '_');
}
function csvCell(v) {
    const s = v === null || v === undefined ? '' : String(v);
    return /[",\n\r]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s;
}
function htmlCell(v) {
    return (v === null || v === undefined ? '' : String(v)).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

/**
 * Part 1 (10-12-2026): one of the org's OWN list views inside Candidate Matching, through the standard UI API
 * (getListInfoByName + getListRecordsByName). The list view's filters, columns and default order are the ones set
 * on the standard tab, so a view your team creates there shows up here with no code change.
 * Adds: sort by any sortable column, 50 rows per page with "Load more", search, row selection with mass actions,
 * and "Open in standard list" for kanban, charts, export and the filter editor.
 * 10-12-2026 list controls, like the standard list: gear menu (New, Clone, Rename, Sharing settings, Select fields
 * to display, Edit filters, Delete - handled by the parent's c-cm-list-view-editor through the listaction event;
 * Reset column sorting / widths here), Import, Printable view, Export CSV, the object's custom list buttons
 * (Generate Search Resume on Accounts), inline edit, and the user's sort and column widths kept per list view.
 * Events: openrecord { Id, Name }; listaction { mode }.
 */
export default class CmListView extends NavigationMixin(LightningElement) {
    @api objectApiName;
    @api readOnly = false;

    @api
    get listViewApiName() {
        return this._view;
    }
    set listViewApiName(v) {
        if (v !== this._view) {
            this._view = v;
            this.sortBy = undefined;
            this.widths = {};
            this.restart();
        }
    }
    _view;

    @api
    get search() {
        return this._search;
    }
    set search(v) {
        const s = (v || '').trim();
        if (s !== this._search) {
            this._search = s;
            this.restart();
        }
    }
    _search = '';

    pageToken = FIRST_PAGE;
    // 10-12-2026: switches between 50 and 51 on Refresh so the records are fetched fresh (not the cached page)
    pageSize = PAGE_SIZE;
    nextPageToken;
    rows = [];
    sortBy; // { field, asc } - the user's own sort, kept in their list preferences
    widths = {};
    selectedIds = [];
    draftValues = [];
    error;
    wiredRecords;
    wiredPrefs;

    restart() {
        this.pageToken = FIRST_PAGE;
        this.rows = [];
        this.nextPageToken = undefined;
        this.selectedIds = [];
        this.draftValues = [];
    }

    // ------------------------------------------------------------------ list view definition and preferences

    @wire(getListInfoByName, { objectApiName: '$objectApiName', listViewApiName: '$listViewApiName' })
    info;
    @wire(getObjectInfo, { objectApiName: '$objectApiName' })
    objectInfo;

    @wire(getListPreferences, { objectApiName: '$objectApiName', listViewApiName: '$listViewApiName' })
    handlePrefs(result) {
        this.wiredPrefs = result;
        const d = result.data;
        if (!d) return;
        this.widths = { ...(d.columnWidths || {}) };
        const o = (d.orderedBy || [])[0];
        if (o && o.fieldApiName && !this.sortBy) {
            this.sortBy = { field: o.fieldApiName, asc: o.isAscending !== false };
            this.restart();
        }
    }

    get displayColumns() {
        return this.info && this.info.data ? this.info.data.displayColumns || [] : [];
    }
    get qualifiedFields() {
        const cols = this.displayColumns;
        return cols.length ? cols.map((c) => this.objectApiName + '.' + c.fieldApiName) : undefined;
    }
    get optionalFields() {
        return [this.objectApiName + '.Name'];
    }
    get sortParam() {
        if (this.sortBy) return [(this.sortBy.asc ? '' : '-') + this.objectApiName + '.' + this.sortBy.field];
        const ordered = this.info && this.info.data ? this.info.data.orderedBy || [] : [];
        return ordered.map((o) => (o.isAscending ? '' : '-') + this.objectApiName + '.' + o.fieldApiName);
    }
    get searchParam() {
        return this._search && this._search.length >= 2 ? this._search : null;
    }
    /** describe of a plain field of the object that the user may edit in the table */
    editField(path) {
        const d = this.objectInfo && this.objectInfo.data;
        if (this.readOnly || !d || path.includes('.')) return undefined;
        const f = d.fields[path];
        return f && f.updateable && EDIT_TYPES[f.dataType] ? f : undefined;
    }

    // ------------------------------------------------------------------ records

    @wire(getListRecordsByName, {
        objectApiName: '$objectApiName',
        listViewApiName: '$listViewApiName',
        fields: '$qualifiedFields',
        optionalFields: '$optionalFields',
        pageSize: '$pageSize',
        pageToken: '$pageToken',
        sortBy: '$sortParam',
        searchTerm: '$searchParam'
    })
    handleRecords(result) {
        this.wiredRecords = result;
        const { data, error } = result;
        if (data) {
            this.error = undefined;
            const cols = this.displayColumns;
            const page = (data.records || []).map((rec) => {
                const row = { Id: rec.id, Name: cell(rec, 'Name') || rec.id };
                cols.forEach((c, i) => {
                    // editable columns hold the stored value (dates, numbers, true / false); others the display text
                    row[key(c.fieldApiName)] = i > 0 && this.editField(c.fieldApiName) ? raw(rec, c.fieldApiName) : cell(rec, c.fieldApiName);
                });
                return row;
            });
            const first = !data.currentPageToken || data.currentPageToken === FIRST_PAGE;
            this.rows = first ? page : this.rows.concat(page.filter((r) => !this.rows.some((x) => x.Id === r.Id)));
            this.nextPageToken = data.nextPageToken || undefined;
        } else if (error) {
            this.error = errorText(error);
            this.rows = [];
        }
    }

    get loading() {
        return !this.error && (!this.info || (!this.info.data && !this.info.error) || !this.wiredRecords || (!this.wiredRecords.data && !this.wiredRecords.error));
    }
    get infoError() {
        return this.info && this.info.error ? errorText(this.info.error) : '';
    }
    get errorMessage() {
        return this.infoError || this.error || '';
    }
    get columns() {
        const sortable = new Set(this.displayColumns.filter((c) => c.sortable).map((c) => c.fieldApiName));
        return this.displayColumns.map((c, i) => {
            const width = this.widths[c.fieldApiName];
            let col;
            if (i === 0) {
                col = {
                    label: c.label,
                    fieldName: key(c.fieldApiName),
                    type: 'button',
                    sortable: sortable.has(c.fieldApiName),
                    typeAttributes: { label: { fieldName: key(c.fieldApiName) }, name: 'open', variant: 'base', title: 'Open details' }
                };
            } else {
                const f = this.editField(c.fieldApiName);
                col = { label: c.label, fieldName: key(c.fieldApiName), type: f ? EDIT_TYPES[f.dataType] : 'text', sortable: sortable.has(c.fieldApiName), editable: !!f };
                if (f && f.dataType === 'Date') col.typeAttributes = { year: 'numeric', month: 'short', day: '2-digit' };
                if (f && f.dataType === 'Percent') col.typeAttributes = { maximumFractionDigits: 2 };
            }
            // 10-12-2026: widths under 100px (saved by an automatic resize) are ignored
            if (width && width >= 100) col.initialWidth = width;
            return col;
        });
    }
    get sortedBy() {
        return this.sortBy ? key(this.sortBy.field) : undefined;
    }
    get sortedDirection() {
        return this.sortBy && !this.sortBy.asc ? 'desc' : 'asc';
    }
    get sortText() {
        if (!this.sortBy) return '';
        const col = this.displayColumns.find((c) => c.fieldApiName === this.sortBy.field);
        return 'Sorted by ' + (col ? col.label : this.sortBy.field) + (this.sortBy.asc ? ' ↑' : ' ↓');
    }
    handleSort(event) {
        const col = this.displayColumns.find((c) => key(c.fieldApiName) === event.detail.fieldName);
        if (!col) return;
        this.sortBy = { field: col.fieldApiName, asc: event.detail.sortDirection !== 'desc' };
        this.restart();
        this.savePrefs({ orderedBy: [{ fieldApiName: col.fieldApiName, isAscending: this.sortBy.asc }] });
    }
    handleResize(event) {
        // 10-12-2026: only a column the user dragged is saved (the table also resizes itself)
        if (!event.detail.isUserTriggered) return;
        const widths = event.detail.columnWidths || [];
        const next = {};
        this.displayColumns.forEach((c, i) => {
            if (widths[i]) next[c.fieldApiName] = Math.round(widths[i]);
        });
        this.widths = next;
        window.clearTimeout(this._widthTimer);
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._widthTimer = window.setTimeout(() => this.savePrefs({ columnWidths: next }), 800);
    }
    /** the user's own sort / widths for this list view, like the standard list (best effort) */
    async savePrefs(prefs) {
        try {
            await updateListPreferences({ objectApiName: this.objectApiName, listViewApiName: this.listViewApiName, ...prefs });
        } catch (e) {
            // preferences are a convenience; the list still works
        }
    }
    async resetSort() {
        this.sortBy = undefined;
        this.restart();
        await this.savePrefs({ orderedBy: [] });
        this.toast('Column sorting reset', 'The list view\'s own order is used again.', 'success');
    }
    async resetWidths() {
        const reset = {};
        this.displayColumns.forEach((c) => {
            reset[c.fieldApiName] = 0;
        });
        this.widths = {};
        // draw the table again so it drops the widths the user dragged
        this.tableHidden = true;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        window.setTimeout(() => {
            this.tableHidden = false;
        }, 0);
        await this.savePrefs({ columnWidths: reset });
        this.toast('Column widths reset', '', 'success');
    }

    tableHidden = false;
    /** 10-12-2026 evening: chart of the loaded rows, grouped by any column of the list view */
    showChart = false;
    get chartGroupOptions() {
        return this.displayColumns.slice(1).map((c) => ({ label: c.label, value: key(c.fieldApiName) }));
    }
    chartBarClick() {
        this.toast('Tip', 'Use Edit Filters in the gear menu to filter this list view.', 'info');
    }
    get hasRows() {
        return this.rows.length > 0 && !this.tableHidden;
    }
    get isEmpty() {
        return !this.loading && !this.errorMessage && this.rows.length === 0;
    }
    get countText() {
        const n = this.rows.length;
        return n + (n === 1 ? ' item' : ' items') + (this.nextPageToken ? ' shown - more below' : '');
    }
    get hasMore() {
        return !!this.nextPageToken;
    }
    loadMore() {
        if (this.nextPageToken) this.pageToken = this.nextPageToken;
    }
    get hideCheckbox() {
        return this.readOnly;
    }
    get hasSelection() {
        return this.selectedIds.length > 0;
    }
    handleSelect(event) {
        this.selectedIds = (event.detail.selectedRows || []).map((r) => r.Id);
    }
    async massDone() {
        this.restart();
        await refreshApex(this.wiredRecords);
    }
    handleRowAction(event) {
        const row = event.detail.row;
        this.dispatchEvent(new CustomEvent('openrecord', { detail: { Id: row.Id, Name: row.Name } }));
    }
    async handleSave(event) {
        const drafts = event.detail.draftValues || [];
        const byKey = {};
        this.displayColumns.forEach((c) => {
            byKey[key(c.fieldApiName)] = c.fieldApiName;
        });
        const results = await Promise.allSettled(
            drafts.map((d) => {
                const fields = { Id: d.Id };
                Object.keys(d).forEach((k) => {
                    if (k !== 'Id' && byKey[k]) fields[byKey[k]] = d[k];
                });
                return updateRecord({ fields });
            })
        );
        const failed = results.filter((r) => r.status === 'rejected');
        if (failed.length) {
            this.toast('Some changes were not saved', failed.length + ' of ' + drafts.length + ': ' + errorText(failed[0].reason), 'error');
        } else {
            this.toast('Saved', drafts.length + (drafts.length === 1 ? ' record' : ' records') + ' updated.', 'success');
            this.draftValues = [];
        }
        this.restart();
        await refreshApex(this.wiredRecords);
    }

    // ------------------------------------------------------------------ list controls

    get flags() {
        return this.info && this.info.data ? this.info.data : {};
    }
    get menuItems() {
        const f = this.flags;
        const can = (flag) => f[flag] !== false;
        return [
            { value: 'new', label: 'New', disabled: false },
            { value: 'clone', label: 'Clone', disabled: !can('cloneable') },
            { value: 'rename', label: 'Rename', disabled: !can('updateable') },
            { value: 'sharing', label: 'Sharing Settings', disabled: !can('updateable') || f.visibilityEditable === false },
            { value: 'fields', label: 'Select Fields to Display', disabled: !can('updateable') },
            { value: 'filters', label: 'Edit Filters', disabled: !can('updateable') },
            { value: 'delete', label: 'Delete', disabled: !can('deletable') },
            { value: 'chart', label: this.showChart ? 'Hide Chart' : 'Show Chart', disabled: false },
            { value: 'resetSort', label: 'Reset Column Sorting', disabled: false },
            { value: 'resetWidths', label: 'Reset Column Widths', disabled: false }
        ];
    }
    handleMenu(event) {
        const v = event.detail.value;
        if (v === 'chart') this.showChart = !this.showChart;
        else if (v === 'resetSort') this.resetSort();
        else if (v === 'resetWidths') this.resetWidths();
        else this.dispatchEvent(new CustomEvent('listaction', { detail: { mode: v } }));
    }
    get listButtons() {
        return (LIST_BUTTONS[this.objectApiName] || []).map((b) => ({ ...b, disabled: !this.hasSelection }));
    }
    runListButton(event) {
        const b = (LIST_BUTTONS[this.objectApiName] || []).find((x) => x.name === event.currentTarget.dataset.name);
        if (!b || !this.hasSelection) return;
        this[NavigationMixin.Navigate]({ type: 'standard__webPage', attributes: { url: b.url.replace('{ids}', this.selectedIds.join(',')) } });
    }
    get canImport() {
        if (this.readOnly) return false;
        return ['Lead', 'Account', 'Contact'].includes(this.objectApiName) || (this.objectApiName || '').endsWith('__c');
    }
    /** the standard Data Import Wizard for this object */
    openImport() {
        this[NavigationMixin.Navigate]({ type: 'standard__webPage', attributes: { url: '/dataImporter.app?objectSelection=' + this.objectApiName } });
    }
    get viewLabel() {
        return this.info && this.info.data ? this.info.data.label : this.listViewApiName;
    }
    tableData() {
        const cols = this.displayColumns;
        return {
            head: cols.map((c) => c.label),
            body: this.rows.map((r) => cols.map((c) => r[key(c.fieldApiName)]))
        };
    }
    /** printable view of the rows loaded so far, in a new tab with the print dialog */
    printView() {
        const t = this.tableData();
        const html =
            '<!DOCTYPE html><html><head><meta charset="utf-8"><title>' + htmlCell(this.viewLabel) + '</title>' +
            '<style>body{font:12px Arial,sans-serif;margin:16px}h1{font-size:16px}table{border-collapse:collapse;width:100%}' +
            'th,td{border:1px solid #ccc;padding:4px 6px;text-align:left;vertical-align:top}th{background:#f3f3f3}</style></head><body>' +
            '<h1>' + htmlCell(this.viewLabel) + ' (' + t.body.length + ')</h1><table><thead><tr>' +
            t.head.map((h) => '<th>' + htmlCell(h) + '</th>').join('') + '</tr></thead><tbody>' +
            t.body.map((r) => '<tr>' + r.map((v) => '<td>' + htmlCell(v) + '</td>').join('') + '</tr>').join('') +
            '</tbody></table><script>window.onload=function(){window.print();}<\/script></body></html>';
        this.openBlob(html, 'text/html', null);
    }
    exportCsv() {
        const t = this.tableData();
        const csv = '\uFEFF' + [t.head, ...t.body].map((r) => r.map(csvCell).join(',')).join('\r\n');
        this.openBlob(csv, 'text/csv', (this.viewLabel || 'list').replace(/[^A-Za-z0-9]+/g, '_') + '.csv');
    }
    openBlob(content, type, fileName) {
        try {
            const url = URL.createObjectURL(new Blob([content], { type: type + ';charset=utf-8' }));
            const a = document.createElement('a');
            a.href = url;
            a.target = '_blank';
            if (fileName) a.download = fileName;
            a.click();
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            window.setTimeout(() => URL.revokeObjectURL(url), 60000);
        } catch (e) {
            this.toast('Could not open it', 'Use Open in standard list instead. ' + errorText(e), 'error');
        }
    }
    openStandard() {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: this.objectApiName, actionName: 'list' },
            state: { filterName: this.listViewApiName }
        });
    }
    @api
    refresh() {
        // 10-12-2026: keep the rows on screen until the fresh page arrives (clearing them showed "0 items" when the
        // cached answer did not change); a new page size makes the list fetch fresh after a filter or view change
        this.pageToken = FIRST_PAGE;
        this.nextPageToken = undefined;
        this.selectedIds = [];
        this.draftValues = [];
        this.pageSize = this.pageSize === PAGE_SIZE ? PAGE_SIZE + 1 : PAGE_SIZE;
        return Promise.allSettled([refreshApex(this.info), refreshApex(this.wiredPrefs)]);
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
