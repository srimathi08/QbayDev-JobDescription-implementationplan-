import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { refreshApex } from '@salesforce/apex';
import { getListInfoByName, getListRecordsByName } from 'lightning/uiListsApi';

const PAGE_SIZE = 50;
const FIRST_PAGE = '0';

function errorText(e) {
    if (!e) return '';
    if (Array.isArray(e.body) && e.body.length) return e.body[0].message;
    if (e.body && e.body.message) return e.body.message;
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
function key(path) {
    return path.replace(/\./g, '_');
}

/**
 * Part 1 (10-12-2026): one of the org's OWN list views inside Candidate Matching, through the standard UI API
 * (getListInfoByName + getListRecordsByName). The list view's filters, columns and default order are the ones set
 * on the standard tab, so a view your team creates there shows up here with no code change.
 * Adds: sort by any sortable column, 50 rows per page with "Load more", search, row selection with mass actions,
 * and "Open in standard list" for kanban, charts, export and the filter editor.
 * Events: openrecord { Id, Name } - the parent opens its detail drawer.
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
    nextPageToken;
    rows = [];
    sortBy; // { field, asc }
    selectedIds = [];
    error;
    wiredRecords;

    restart() {
        this.pageToken = FIRST_PAGE;
        this.rows = [];
        this.nextPageToken = undefined;
        this.selectedIds = [];
    }

    // ------------------------------------------------------------------ list view definition

    @wire(getListInfoByName, { objectApiName: '$objectApiName', listViewApiName: '$listViewApiName' })
    info;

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

    // ------------------------------------------------------------------ records

    @wire(getListRecordsByName, {
        objectApiName: '$objectApiName',
        listViewApiName: '$listViewApiName',
        fields: '$qualifiedFields',
        optionalFields: '$optionalFields',
        pageSize: PAGE_SIZE,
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
                cols.forEach((c) => {
                    row[key(c.fieldApiName)] = cell(rec, c.fieldApiName);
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
            if (i === 0) {
                return {
                    label: c.label,
                    fieldName: key(c.fieldApiName),
                    type: 'button',
                    sortable: sortable.has(c.fieldApiName),
                    typeAttributes: { label: { fieldName: key(c.fieldApiName) }, name: 'open', variant: 'base', title: 'Open details' }
                };
            }
            return { label: c.label, fieldName: key(c.fieldApiName), type: 'text', sortable: sortable.has(c.fieldApiName) };
        });
    }
    get sortedBy() {
        return this.sortBy ? key(this.sortBy.field) : undefined;
    }
    get sortedDirection() {
        return this.sortBy && !this.sortBy.asc ? 'desc' : 'asc';
    }
    handleSort(event) {
        const col = this.displayColumns.find((c) => key(c.fieldApiName) === event.detail.fieldName);
        if (!col) return;
        this.sortBy = { field: col.fieldApiName, asc: event.detail.sortDirection !== 'desc' };
        this.restart();
    }
    get hasRows() {
        return this.rows.length > 0;
    }
    get isEmpty() {
        return !this.loading && !this.errorMessage && this.rows.length === 0;
    }
    get countText() {
        const n = this.rows.length;
        return n + (n === 1 ? ' record' : ' records') + (this.nextPageToken ? ' shown - more below' : '');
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
    openStandard() {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: this.objectApiName, actionName: 'list' },
            state: { filterName: this.listViewApiName }
        });
    }
    @api
    refresh() {
        this.restart();
        return refreshApex(this.wiredRecords);
    }
}
