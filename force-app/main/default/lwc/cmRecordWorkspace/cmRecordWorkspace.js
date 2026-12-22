import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { encodeDefaultFieldValues } from 'lightning/pageReferenceUtils';
import { updateRecord, getRecordCreateDefaults } from 'lightning/uiRecordApi';
import { getObjectInfo, getPicklistValues, getPicklistValuesByRecordType } from 'lightning/uiObjectInfoApi';
import { getListInfosByObjectName } from 'lightning/uiListsApi';
import getRecords from '@salesforce/apex/CmWorkspaceController.getRecords';
import countTabs from '@salesforce/apex/CmWorkspaceController.countTabs';
import getRecordTypes from '@salesforce/apex/CmWorkspaceController.getRecordTypes';
import getRelated from '@salesforce/apex/CmWorkspaceController.getRelated';

import USER_ID from '@salesforce/user/Id';
import { withScheme } from 'c/cmDatatable';

const PAGE = 50;
const BOARD_PAGE = 20;
const MASTER_RT = '012000000000000AAA';
const NEW_VIEW = '__new_list_view';
const COL_TYPES = { String: 'text', Email: 'email', Phone: 'phone', Url: 'webUrl', TextArea: 'text', Picklist: 'text', Double: 'number', Int: 'number', Currency: 'currency', Percent: 'percent', Date: 'date-local', DateTime: 'date', Boolean: 'boolean' };
const NO_PICK = new Set(['Address', 'Location', 'Base64', 'EncryptedString', 'ComplexValue', 'MultiPicklist']);
const DRAWER_TABS = [
    { key: 'details', label: 'Details' },
    { key: 'related', label: 'Related' },
    { key: 'activity', label: 'Activity' },
    { key: 'chatter', label: 'Chatter' }
];

function errorText(e) {
    if (!e) return 'Unknown error';
    if (e.body && e.body.message) return e.body.message;
    if (e.body && e.body.output && e.body.output.errors && e.body.output.errors.length) return e.body.output.errors[0].message;
    return e.message || String(e);
}
// 10-12-2026 evening: filter builder operators (Candidate Matching view)
const FILTER_OPS = [
    { label: 'equals', value: 'eq' },
    { label: 'not equal to', value: 'ne' },
    { label: 'contains', value: 'contains' },
    { label: 'does not contain', value: 'notcontains' },
    { label: 'starts with', value: 'starts' },
    { label: 'greater than', value: 'gt' },
    { label: 'less than', value: 'lt' },
    { label: 'is blank', value: 'blank' },
    { label: 'is not blank', value: 'notblank' }
];
/** one filter condition on one value; several values with commas mean "any of them" for equals / contains */
function matchCond(v, op, want) {
    const blank = v === null || v === undefined || v === '';
    if (op === 'blank') return blank;
    if (op === 'notblank') return !blank;
    const wants = String(want || '')
        .split(',')
        .map((s) => s.trim().toLowerCase())
        .filter(Boolean);
    if (!wants.length) return true;
    const s = blank ? '' : String(v).toLowerCase();
    if (op === 'eq') return wants.some((w) => s === w);
    if (op === 'ne') return wants.every((w) => s !== w);
    if (op === 'contains') return wants.some((w) => s.includes(w));
    if (op === 'notcontains') return wants.every((w) => !s.includes(w));
    if (op === 'starts') return wants.some((w) => s.startsWith(w));
    if (blank) return false;
    const a = Number(v);
    const b = Number(wants[0]);
    const numeric = !isNaN(a) && !isNaN(b) && typeof v !== 'boolean';
    const cmp = numeric ? a - b : s.localeCompare(wants[0]);
    return op === 'gt' ? cmp > 0 : cmp < 0;
}
function csvCell(v) {
    const s = v === null || v === undefined ? '' : String(v);
    return /[",\n\r]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s;
}
function flat(field) {
    return field.replace(/\./g, '_');
}
function pick(rec, path) {
    return path.split('.').reduce((o, k) => (o === null || o === undefined ? undefined : o[k]), rec);
}
function fmtWhen(v) {
    if (!v) return '';
    return new Date(v).toLocaleString('en-IN', { day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' });
}

/**
 * CM-02: reusable record workspace inside the Candidate Matching tab. One object, its EXISTING record types as tabs,
 * a debounced search, named filters, a table with inline edit (and, for Opportunity, a board by stage), "+ New"
 * with a record type picker, and a detail drawer (Details / Related / Activity / Chatter).
 *
 * recordTypeTabs: [{ key, label, rts: [DeveloperName], filter, readOnly, board, columns, note }]
 * columns:        [{ label, field, type, editable, initialWidth }]   (field may be a path such as Account.Name)
 * listViews:      [{ key, label, filter }] - extra chips (named filters on the server)
 * filterFields:   [{ field, label }] - picklist filters (exact value)
 * rowActions:     [{ label, name }] - extra row actions, sent as a "customaction" event
 * Events: openjob { jobId, jobName } for job (Resourcing) rows; customaction { action, row }.
 *
 * Part 1 (10-12-2026), standard features:
 *  - "View" picker with the org's OWN list views (c-cm-list-view: their filters and columns, sort, paging, search,
 *    "Open in standard list" for kanban / charts / export);
 *  - row selection with mass Change owner / Change status (c-cm-mass-actions) and column sort in the table;
 *  - drawer Related = the page layout's related lists (c-cm-related-lists) + the recruiting lists;
 *    Activity split into Upcoming & overdue / Past; Chatter with comments, likes and follow (c-cm-chatter-feed);
 *    "Open full record" for everything else on the standard record page.
 */
export default class CmRecordWorkspace extends NavigationMixin(LightningElement) {
    @api objectApiName;
    @api recordTypeTabs = [];
    @api columns = [];
    @api listViews = [];
    @api filterFields = [];
    @api rowActions = [];
    @api jobRecordTypes = [];
    @api readOnly = false;
    @api showDays = false;
    @api createLabel = 'New';
    @api emptyText = 'Nothing here yet.';
    /** CM-LD: shown (with "+ New") when the object has no records at all for the current scope. */
    @api emptyAllText;
    /** CM-LD: the page header has the Refresh button, so the card does not repeat it. */
    @api hideRefresh = false;
    /** CM-LD: tab counts - one light query of this field; a tab counts rows whose value equals tab.criteria[countField]. */
    @api countField;
    /** CM-LD: 'mine' = owned by me (header Mine / Team switch). */
    @api
    get ownerScope() {
        return this._scope;
    }
    set ownerScope(v) {
        const changed = this._scope !== undefined && this._scope !== v;
        this._scope = v;
        if (changed) this.refresh();
    }
    _scope;
    counts;

    activeTab;
    listView;
    search = '';
    criteria = {};
    days = '';
    view = 'table';
    rows;
    loading = false;
    limit = PAGE;
    draftValues = [];
    rtList = [];
    cache = new Map();

    drawerId;
    drawerName;
    drawerRow;
    drawerTab = 'details';
    related;
    relatedLoading = false;

    newOpen = false;
    newRtId;

    // Part 1: org list views, selection, sort
    orgView = '';
    selectedIds = [];
    sortField;
    sortDir = 'asc';

    @wire(getListInfosByObjectName, { objectApiName: '$objectApiName', pageSize: 100 })
    orgLists;

    get viewOptions() {
        const lists = this.orgLists && this.orgLists.data ? this.orgLists.data.lists || [] : [];
        const opts = [{ label: 'Candidate Matching view', value: '' }].concat(lists.map((l) => ({ label: l.label, value: l.apiName })));
        if (!this.isReadOnly && lists.length) opts.push({ label: '+ New list view…', value: NEW_VIEW });
        return opts;
    }
    get hasOrgViews() {
        return this.viewOptions.length > 1;
    }
    /** gear-menu actions from c-cm-list-view: the editor dialog does them */
    handleListAction(event) {
        const ed = this.template.querySelector('c-cm-list-view-editor');
        if (ed) ed.open(event.detail.mode);
    }
    /** a list view was created, changed or deleted: reload the picker and show the right view */
    async listViewChanged(event) {
        const { apiName, deleted, created } = event.detail;
        try {
            await refreshApex(this.orgLists);
        } catch (e) {
            // the picker refreshes on the next visit
        }
        if (deleted) {
            this.orgView = '';
            this.load();
        } else {
            this.orgView = apiName;
            this.view = 'table';
            const lv = this.template.querySelector('c-cm-list-view');
            if (lv) await lv.refresh();
            // like the standard New: set the filters of the new view next
            const ed = this.template.querySelector('c-cm-list-view-editor');
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            if (created && ed) window.setTimeout(() => ed.open('filters'), 400);
        }
    }
    get isOrgView() {
        return !!this.orgView;
    }
    get isCmView() {
        return !this.orgView;
    }
    get showTabs() {
        return this.hasTabs && this.isCmView;
    }
    handleOrgView(event) {
        if (event.detail.value === NEW_VIEW) {
            // keep the current view selected; the dialog creates the new one
            event.target.value = this.orgView;
            const ed = this.template.querySelector('c-cm-list-view-editor');
            if (ed) ed.open('new');
            return;
        }
        this.orgView = event.detail.value;
        this.selectedIds = [];
        if (this.orgView) this.view = 'table';
        else this.load();
    }
    openFromList(event) {
        this.openDrawer(event.detail);
    }
    get hideCheckbox() {
        return this.isReadOnly;
    }
    get hasSelection() {
        return this.selectedIds.length > 0;
    }
    handleSelect(event) {
        this.selectedIds = (event.detail.selectedRows || []).map((r) => r.Id);
    }
    massDone() {
        this.selectedIds = [];
        this.refresh();
    }
    handleSort(event) {
        this.sortField = event.detail.fieldName;
        this.sortDir = event.detail.sortDirection;
    }

    /**
     * CM-NAV (15-12-2026): panelOnly shows only the detail drawer (no list, no queries for the list);
     * openRecordId / openRecordName open that record's drawer, here or on top of the list.
     * The drawer sends drawerclose when it is closed, so the page can clear c__rec in the URL.
     */
    @api panelOnly = false;
    @api
    get openRecordName() {
        return this._openName;
    }
    set openRecordName(v) {
        this._openName = v;
        if (v && this.drawerId && this.drawerId === this._openId) this.drawerName = v;
    }
    _openName;
    @api
    get openRecordId() {
        return this._openId;
    }
    set openRecordId(v) {
        this._openId = v;
        if (v && v !== this.drawerId) this.openDrawer({ Id: v, Name: this._openName || '' });
        else if (!v && this.drawerId && this.panelOnly) this.drawerId = undefined;
    }
    _openId;
    /**
     * 17-12-2026: open on a tab, an org list view or the New form, from a link (Magic Search):
     * { rt: record type developer name, orgView: list view API name, create: true, nonce }.
     */
    @api
    get openWith() {
        return this._openWith;
    }
    set openWith(v) {
        const fresh = v && (!this._openWith || v.nonce !== this._openWith.nonce);
        this._openWith = v;
        if (fresh && this._connected) this.applyOpenWith(true);
    }
    _openWith;
    _connected = false;
    _pendingCreateRt;
    applyOpenWith(reload) {
        const o = this._openWith || {};
        const tab = o.rt ? (this.recordTypeTabs || []).find((t) => (t.rts || []).includes(o.rt)) : undefined;
        if (tab) this.activeTab = tab.key;
        if (o.orgView) {
            this.orgView = o.orgView;
            this.view = 'table';
        } else if (reload) {
            this.orgView = '';
            this.load();
        }
        if (o.create) {
            this._pendingCreateRt = o.rt || '';
            this.openNewFor();
        }
    }
    /** the New form with the asked record type, once the record types are loaded */
    openNewFor() {
        if (this._pendingCreateRt === undefined || !this.rtList || !this.rtList.length) return;
        const rt = this.rtList.find((r) => r.devName === this._pendingCreateRt && r.available);
        this._pendingCreateRt = undefined;
        this.openNew();
        if (rt) this.newRtId = rt.id;
    }
    get showList() {
        return !this.panelOnly;
    }

    // CM-MSG-4 (15-12-2026): failed loads say so, with Retry, instead of hidden counts or an empty record type list
    countsError;
    rtError;
    loadRecordTypes() {
        this.rtError = undefined;
        getRecordTypes({ objectApiName: this.objectApiName })
            .then((r) => {
                this.rtList = r || [];
                this.openNewFor();
            })
            .catch((e) => {
                this.rtList = [];
                this.rtError = 'Could not load the record types. ' + errorText(e);
            });
    }
    retryCounts() {
        this.countsError = undefined;
        this.loadCounts();
    }
    /** panel-only sits on top of Candidate 360 and other popups */
    get scrimClass() {
        return 'cm-ws-scrim' + (this.panelOnly ? ' cm-ws-top' : '');
    }
    get drawerClass() {
        return 'cm-ws-drawer' + (this.panelOnly ? ' cm-ws-top' : '');
    }

    connectedCallback() {
        if (this.panelOnly) return;
        this.activeTab = (this.recordTypeTabs[0] || {}).key;
        this._connected = true;
        if (this._openWith) this.applyOpenWith(false);
        this.loadRecordTypes();
        if (this._scope === undefined) this._scope = '';
        this.load();
        this.loadCounts();
    }
    // Fix 5 (14-12-2026): if a section inside this page crashes, show a message with Reload instead of a blank page
    childError;
    errorCallback(error, stack) {
        this.childError = (error && error.message) || 'Unknown error';
        // eslint-disable-next-line no-console
        console.error('Record workspace section error', error, stack);
    }
    get hasChildError() {
        return !!this.childError;
    }
    handleReloadAfterError() {
        this.childError = undefined;
        window.location.reload();
    }
    disconnectedCallback() {
        window.clearTimeout(this._searchTimer);
    }

    // ------------------------------------------------------------------ picklist filters

    @wire(getObjectInfo, { objectApiName: '$objectApiName' })
    objectInfo;

    get defaultRtId() {
        const d = this.objectInfo && this.objectInfo.data;
        return d ? d.defaultRecordTypeId || MASTER_RT : undefined;
    }
    @wire(getPicklistValuesByRecordType, { objectApiName: '$filterObject', recordTypeId: '$defaultRtId' })
    filterPicklists;

    get filterObject() {
        return this.filterFields && this.filterFields.length ? this.objectApiName : undefined;
    }
    get filterControls() {
        const pv = this.filterPicklists && this.filterPicklists.data ? this.filterPicklists.data.picklistFieldValues : {};
        return (this.filterFields || []).map((f) => ({
            ...f,
            key: f.field,
            value: this.criteria[f.field] || '',
            options: [{ label: 'Any ' + f.label.toLowerCase(), value: '' }].concat(
                ((pv[f.field] && pv[f.field].values) || []).map((v) => ({ label: v.label, value: v.value }))
            )
        }));
    }
    get hasFilterControls() {
        return this.filterControls.length > 0;
    }
    handleCriteria(event) {
        const field = event.target.dataset.field;
        this.criteria = { ...this.criteria, [field]: event.detail.value };
        this.load();
    }
    get dayOptions() {
        return [
            { label: 'Any date', value: '' },
            { label: 'Today', value: '1' },
            { label: 'Last 7 days', value: '7' },
            { label: 'Last 30 days', value: '30' },
            { label: 'Last 90 days', value: '90' }
        ];
    }
    handleDays(event) {
        this.days = event.detail.value;
        this.load();
    }

    // ------------------------------------------------------------------ tabs, views, search

    get tab() {
        return (this.recordTypeTabs || []).find((t) => t.key === this.activeTab) || {};
    }
    get tabItems() {
        const c = this.counts;
        return (this.recordTypeTabs || []).map((t) => ({
            ...t,
            label: c && c[t.key] !== undefined ? `${t.label} (${c[t.key]}${c._max ? '+' : ''})` : t.label,
            cls: t.key === this.activeTab ? 'is-on' : ''
        }));
    }
    get hasTabs() {
        return (this.recordTypeTabs || []).length > 1;
    }
    handleTab(event) {
        this.activeTab = event.currentTarget.dataset.key;
        if (!this.canBoard) this.view = 'table';
        this.load();
    }
    get viewItems() {
        return (this.listViews || []).map((v) => ({ ...v, cls: v.key === this.listView ? 'is-on' : '' }));
    }
    get hasListViews() {
        return (this.listViews || []).length > 0;
    }
    handleListView(event) {
        const key = event.currentTarget.dataset.key;
        this.listView = this.listView === key ? undefined : key;
        this.load();
    }
    handleSearch(event) {
        const v = event.target.value || '';
        window.clearTimeout(this._searchTimer);
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._searchTimer = window.setTimeout(() => {
            this.search = v;
            this.load();
        }, 300);
    }
    get tabNote() {
        return this.tab.note || '';
    }
    get isReadOnly() {
        return this.readOnly || this.tab.readOnly === true;
    }
    get canCreate() {
        // objects without record types (Lead) create with the master type
        return !this.isReadOnly && (this.rtList.length === 0 || this.newRtOptions.length > 0);
    }
    /**
     * Part 1b (10-12-2026): a kanban on any object, grouped by a picklist the user picks ("Group by"), like the
     * standard list view kanban: Opportunity by Stage, Lead by Status, Account by Type / Status / Rating ...
     * A tab can switch it off with board: false.
     */
    get canBoard() {
        return this.tab.board !== false && this.boardFieldOptions.length > 0;
    }
    get boardFieldOptions() {
        const d = this.objectInfo && this.objectInfo.data;
        if (!d) return [];
        return Object.values(d.fields)
            .filter((f) => f.dataType === 'Picklist' && f.apiName !== 'ForecastCategoryName')
            .map((f) => ({ label: f.label, value: f.apiName }))
            .sort((a, b) => a.label.localeCompare(b.label));
    }
    get boardField() {
        const opts = this.boardFieldOptions.map((o) => o.value);
        if (this._boardField && opts.includes(this._boardField)) return this._boardField;
        const preferred = { Opportunity: 'StageName', Lead: 'Status', Case: 'Status', Account: 'Type' }[this.objectApiName];
        if (preferred && opts.includes(preferred)) return preferred;
        return ['Status__c', 'Stage__c', 'Status'].find((f) => opts.includes(f)) || opts[0];
    }
    _boardField;
    get boardFieldPath() {
        return this.isBoard && this.boardField ? this.objectApiName + '.' + this.boardField : undefined;
    }
    handleBoardField(event) {
        this._boardField = event.detail.value;
        this.load();
    }
    get isStageBoard() {
        return this.objectApiName === 'Opportunity' && this.boardField === 'StageName';
    }
    get isBoard() {
        return this.view === 'board' && this.canBoard;
    }
    get showBoardSwitch() {
        return this.canBoard && this.isCmView;
    }
    get tableCls() {
        return this.view === 'table' ? 'is-on' : '';
    }
    get boardCls() {
        return this.view === 'board' ? 'is-on' : '';
    }
    showTable() {
        this.view = 'table';
    }
    showBoard() {
        this.view = 'board';
        this.load();
    }

    // ------------------------------------------------------------------ data

    get baseColumns() {
        return (this.tab.columns && this.tab.columns.length ? this.tab.columns : this.columns) || [];
    }
    /**
     * 10-12-2026: the Candidate Matching view's columns can be picked and reordered by each user
     * (gear menu > Select Fields to Display); kept in this browser per object and tab. Name stays first.
     */
    get activeColumns() {
        const pickedCols = this.pickedColumns;
        const base = this.baseColumns;
        if (!pickedCols) return base;
        const d = this.objectInfo && this.objectInfo.data;
        const out = [];
        pickedCols.forEach((f) => {
            const known = base.find((c) => c.field === f);
            if (known) {
                out.push(known);
                return;
            }
            const fi = d && d.fields[f];
            if (!fi) return;
            out.push({ field: f, label: fi.label, type: COL_TYPES[fi.dataType] || 'text', editable: fi.updateable && !!COL_TYPES[fi.dataType] && fi.dataType !== 'DateTime' });
        });
        if (!out.length || out[0].field !== 'Name') {
            const name = base.find((c) => c.field === 'Name') || { field: 'Name', label: 'Name' };
            return [name].concat(out.filter((c) => c.field !== 'Name'));
        }
        return out;
    }
    colKey() {
        return 'cmCols:' + this.objectApiName + ':' + (this.activeTab || 'all');
    }
    get pickedColumns() {
        // eslint-disable-next-line no-unused-expressions
        this.colsVersion;
        try {
            const v = window.localStorage.getItem(this.colKey());
            const list = v ? JSON.parse(v) : null;
            return Array.isArray(list) && list.length ? list : null;
        } catch (e) {
            return null;
        }
    }
    colsVersion = 0;
    colsOpen = false;
    colsDraft = [];
    get colOptions() {
        const d = this.objectInfo && this.objectInfo.data;
        const opts = this.baseColumns.map((c) => ({ label: c.label, value: c.field }));
        const have = new Set(opts.map((o) => o.value));
        if (d) {
            Object.values(d.fields).forEach((f) => {
                if (have.has(f.apiName) || f.dataType === 'Reference' || NO_PICK.has(f.dataType)) return;
                opts.push({ label: f.label, value: f.apiName });
            });
        }
        return opts.sort((a, b) => a.label.localeCompare(b.label));
    }
    // ------------------------------------------------------------------ 10-12-2026 evening: filters, chart, print, export

    /**
     * Filter builder of the Candidate Matching view, like the standard list filters: field / operator / value rows,
     * all or any of them. Applied to the loaded records (up to 200, newest first); kept in this browser per
     * object and tab.
     */
    filtVersion = 0;
    filtOpen = false;
    filtDraft = [];
    filtLogicDraft = 'AND';
    filtKey() {
        return 'cmFilt:' + this.objectApiName + ':' + (this.activeTab || 'all');
    }
    get filterState() {
        // eslint-disable-next-line no-unused-expressions
        this.filtVersion;
        try {
            const v = JSON.parse(window.localStorage.getItem(this.filtKey()) || 'null');
            if (v && Array.isArray(v.rows)) return { rows: v.rows, logic: v.logic === 'OR' ? 'OR' : 'AND' };
        } catch (e) {
            // storage blocked or old value: no filters
        }
        return { rows: [], logic: 'AND' };
    }
    get cmFilters() {
        return this.filterState.rows.filter((x) => x.field && x.op);
    }
    get hasCmFilters() {
        return this.cmFilters.length > 0;
    }
    get filterSummary() {
        const n = this.cmFilters.length;
        return n + (n === 1 ? ' filter' : ' filters') + (n > 1 ? ' (' + (this.filterState.logic === 'OR' ? 'any' : 'all') + ')' : '');
    }
    get filteredRows() {
        const rows = this.rows || [];
        const conds = this.cmFilters;
        if (!conds.length) return rows;
        const any = this.filterState.logic === 'OR';
        return rows.filter((r) => {
            const hits = conds.map((c) => matchCond(r[flat(c.field)], c.op, c.value));
            return any ? hits.some(Boolean) : hits.every(Boolean);
        });
    }
    get filterFieldOptions() {
        const d = this.objectInfo && this.objectInfo.data;
        const opts = this.activeColumns.filter((c) => !c.field.includes('.')).map((c) => ({ label: c.label, value: c.field }));
        const have = new Set(opts.map((o) => o.value));
        if (d) {
            Object.values(d.fields).forEach((x) => {
                if (have.has(x.apiName) || x.dataType === 'Reference' || NO_PICK.has(x.dataType)) return;
                opts.push({ label: x.label, value: x.apiName });
            });
        }
        return opts.sort((a, b) => a.label.localeCompare(b.label));
    }
    get filterOperatorOptions() {
        return FILTER_OPS;
    }
    get logicOptions() {
        return [
            { label: 'All conditions (AND)', value: 'AND' },
            { label: 'Any condition (OR)', value: 'OR' }
        ];
    }
    get filtRows() {
        return this.filtDraft.map((x, i) => ({ ...x, label: 'Filter ' + (i + 1), noValue: x.op === 'blank' || x.op === 'notblank' }));
    }
    openFilters() {
        const s = this.filterState;
        this.filtDraft = s.rows.length ? s.rows.map((x) => ({ ...x })) : [{ key: 'f' + Date.now(), field: undefined, op: 'eq', value: '' }];
        this.filtLogicDraft = s.logic;
        this.filtOpen = true;
    }
    closeFilters() {
        this.filtOpen = false;
    }
    addFiltRow() {
        this.filtDraft = [...this.filtDraft, { key: 'f' + Date.now() + this.filtDraft.length, field: undefined, op: 'eq', value: '' }];
    }
    removeFiltRow(event) {
        const k = event.currentTarget.dataset.key;
        this.filtDraft = this.filtDraft.filter((x) => x.key !== k);
    }
    filtError = '';
    handleFiltRow(event) {
        this.filtError = '';
        const k = event.target.dataset.key;
        const part = event.target.dataset.part;
        const v = event.detail && event.detail.value !== undefined ? event.detail.value : event.target.value;
        this.filtDraft = this.filtDraft.map((x) => (x.key === k ? { ...x, [part]: v } : x));
    }
    handleFiltLogic(event) {
        this.filtLogicDraft = event.detail.value;
    }
    applyFilters() {
        // 22-12-2026 (CM-LST-005): a filter with a field and an operator needs a value (except "is blank" / "is not blank")
        const rows = this.filtDraft.filter((x) => x.field && x.op);
        const missing = this.filtDraft.findIndex((x) => x.field && x.op && x.op !== 'blank' && x.op !== 'notblank'
            && (x.value === undefined || x.value === null || String(x.value).trim() === ''));
        if (missing >= 0) {
            this.filtError = 'Pick a value for Filter ' + (missing + 1) + ', or remove that filter.';
            return;
        }
        this.filtError = '';
        this.filtOpen = false;
        this.saveFilters(rows, this.filtLogicDraft);
    }
    clearFilters() {
        this.filtOpen = false;
        this.saveFilters([], 'AND');
    }
    saveFilters(rows, logic) {
        try {
            if (rows.length) window.localStorage.setItem(this.filtKey(), JSON.stringify({ rows, logic }));
            else window.localStorage.removeItem(this.filtKey());
        } catch (e) {
            // storage blocked: the filters last until the page is reloaded
        }
        this.filtVersion++;
        this.load();
    }
    /** a chart bar was clicked: filter the list to that value */
    chartBarClick(event) {
        const { field, value } = event.detail;
        const rows = this.cmFilters.filter((x) => x.field !== field);
        rows.push({ key: 'f' + Date.now(), field, op: value === '' ? 'blank' : 'eq', value });
        this.saveFilters(rows, 'AND');
    }

    /** chart of the loaded (filtered) records: group by a picklist / text column, count or sum of a number field */
    showChart = false;
    get chartGroupOptions() {
        const d = this.objectInfo && this.objectInfo.data;
        const opts = this.boardFieldOptions.slice();
        const have = new Set(opts.map((o) => o.value));
        this.activeColumns.forEach((c) => {
            const fi = d && !c.field.includes('.') ? d.fields[c.field] : undefined;
            const kind = fi ? fi.dataType : c.type;
            if (!have.has(c.field) && c.field !== 'Name' && !['Double', 'Int', 'Currency', 'Percent', 'number', 'currency'].includes(kind)) {
                opts.push({ label: c.label, value: c.field });
                have.add(c.field);
            }
        });
        return opts;
    }
    get chartMeasureOptions() {
        const d = this.objectInfo && this.objectInfo.data;
        if (!d) return [];
        return Object.values(d.fields)
            // amounts and real numbers only (not Fiscal Year / Quarter, Age, Push Count and other system numbers)
            .filter((x) => ['Currency', 'Double', 'Int'].includes(x.dataType) && !x.apiName.endsWith('Id') && (x.custom || x.dataType === 'Currency' || ['Quantity', 'ExpectedRevenue', 'NumberOfEmployees', 'AnnualRevenue'].includes(x.apiName)))
            .map((x) => ({ label: x.label, value: x.apiName }))
            .sort((a, b) => a.label.localeCompare(b.label))
            .slice(0, 15);
    }
    get chartFieldNames() {
        return this.chartGroupOptions.map((o) => o.value).concat(this.chartMeasureOptions.map((o) => o.value)).filter((x) => !x.includes('.'));
    }
    /** rows for the chart: keyed by field API name (not the flattened key) */
    get chartRows() {
        const names = this.chartGroupOptions.map((o) => o.value).concat(this.chartMeasureOptions.map((o) => o.value));
        return this.filteredRows.map((r) => {
            const o = {};
            names.forEach((n) => {
                o[n] = r[flat(n)];
            });
            return o;
        });
    }
    get chartDefault() {
        return this.boardField;
    }

    /** Printable view and CSV of the records in this list (all loaded, filtered and sorted), like the standard list */
    tableData() {
        const cols = this.activeColumns;
        return {
            head: cols.map((c) => c.label),
            body: this.sortedRows.map((r) => cols.map((c) => r[c.field === 'Name' ? 'Name' : flat(c.field)]))
        };
    }
    get listTitle() {
        return (this.tab && this.tab.label ? this.tab.label + ' - ' : '') + (this.objectInfo && this.objectInfo.data ? this.objectInfo.data.labelPlural : this.objectApiName);
    }
    exportCsv() {
        const t = this.tableData();
        const csv = '\uFEFF' + [t.head, ...t.body].map((r) => r.map(csvCell).join(',')).join('\r\n');
        this.openBlob(csv, 'text/csv', this.listTitle.replace(/[^A-Za-z0-9]+/g, '_') + '.csv');
    }
    openBlob(content, type, fileName) {
        try {
            // 11-12-2026: a data link with download (Lightning blocks opening blob: links)
            const a = document.createElement('a');
            a.href = 'data:' + type + ';charset=utf-8,' + encodeURIComponent(content);
            a.download = fileName || 'export.csv';
            a.style.display = 'none';
            document.body.appendChild(a);
            a.click();
            document.body.removeChild(a);
        } catch (e) {
            this.toast('Could not open it', errorText(e), 'error');
        }
    }

    /** 22-12-2026 (CM-LST-017): the standard Data Import Wizard, for the objects it supports. */
    get canImport() {
        const o = this.objectApiName || '';
        return !this.isReadOnly && this.canCreate && (['Account', 'Contact', 'Lead'].includes(o) || o.endsWith('__c'));
    }
    openImport() {
        this[NavigationMixin.Navigate]({
            type: 'standard__webPage',
            attributes: { url: '/dataImporter/dataImporter.app?objectSelection=' + encodeURIComponent(this.objectApiName) }
        });
    }

    get cmMenuItems() {
        const items = [
            { value: 'fields', label: 'Select Fields to Display' },
            { value: 'filters', label: 'Edit Filters' },
            { value: 'chart', label: this.showChart ? 'Hide Chart' : 'Show Chart' },
            { value: 'export', label: 'Export (CSV)' },
            { value: 'resetCols', label: 'Reset Columns' },
            { value: 'resetSort', label: 'Reset Column Sorting' }
        ];
        if (!this.isReadOnly && this.hasOrgViews) items.unshift({ value: 'new', label: 'New List View' });
        return items;
    }
    handleCmMenu(event) {
        const v = event.detail.value;
        if (v === 'new') {
            const ed = this.template.querySelector('c-cm-list-view-editor');
            if (ed) ed.open('new');
        } else if (v === 'fields') {
            this.colsDraft = this.activeColumns.map((c) => c.field);
            this.colsOpen = true;
        } else if (v === 'filters') {
            this.openFilters();
        } else if (v === 'chart') {
            this.showChart = !this.showChart;
            if (this.showChart) this.load();
        } else if (v === 'export') {
            this.exportCsv();
        } else if (v === 'resetCols') {
            this.saveCols(null);
        } else if (v === 'resetSort') {
            this.sortField = undefined;
            this.sortDir = 'asc';
        }
    }
    handleColsDraft(event) {
        this.colsDraft = event.detail.value;
    }
    closeCols() {
        this.colsOpen = false;
    }
    applyCols() {
        if (!this.colsDraft.length) {
            this.toast('Pick fields', 'Pick at least one field.', 'warning');
            return;
        }
        this.colsOpen = false;
        this.saveCols(this.colsDraft);
    }
    saveCols(list) {
        try {
            if (list) window.localStorage.setItem(this.colKey(), JSON.stringify(list));
            else window.localStorage.removeItem(this.colKey());
        } catch (e) {
            // storage blocked: the default columns stay
        }
        this.colsVersion++;
        this.load();
    }
    get fields() {
        const f = this.activeColumns.map((c) => c.field);
        if (this.objectApiName === 'Opportunity') f.push('RecordType.DeveloperName', 'StageName', 'Is_On_Hold__c', 'Account.Name', 'CloseDate');
        if (this.view === 'board' && this.boardField) f.push(this.boardField);
        // fields the user filters or charts on are loaded too
        this.cmFilters.forEach((x) => {
            if (x.field) f.push(x.field);
        });
        if (this.showChart) f.push(...this.chartFieldNames);
        return Array.from(new Set(f));
    }
    get queryKey() {
        return [this.activeTab, this.listView || '', this.search, JSON.stringify(this.queryCriteria), this.days, this.fields.join(',')].join('|');
    }
    /** picklist filters + the tab's own criteria (e.g. Lead Status) + owner scope */
    get queryCriteria() {
        const c = { ...(this.tab.criteria || {}), ...this.criteria };
        if (this._scope === 'mine') c.OwnerId = USER_ID;
        return c;
    }
    /**
     * 11-12-2026: counts on every object's tabs (Accounts, Opportunities ...), not only Leads: one server COUNT() per
     * tab with the tab's record types and filter, and the Mine / Team switch.
     */
    async loadTabCounts() {
        const tabs = {};
        (this.recordTypeTabs || []).forEach((t) => {
            tabs[t.key] = (t.rts || []).join(',') + (t.filter ? '|' + t.filter : '');
        });
        if (!Object.keys(tabs).length) return;
        const criteria = { ...this.criteria };
        if (this._scope === 'mine') criteria.OwnerId = USER_ID;
        try {
            const res = await countTabs({ objectApiName: this.objectApiName, tabs, criteria });
            const out = { ...(res || {}) };
            out._total = Math.max(0, ...Object.values(res || {}));
            out._max = false;
            this.counts = out;
            this.countsError = undefined;
        } catch (e) {
            this.counts = undefined;
            this.countsError = errorText(e); // CM-MSG-4
        }
    }
    async loadCounts() {
        if (!this.countField) {
            this.loadTabCounts();
            return;
        }
        try {
            const recs = await getRecords({
                objectApiName: this.objectApiName,
                fields: [this.countField, 'IsConverted'],
                recordTypes: [],
                search: null,
                filter: null,
                criteria: this._scope === 'mine' ? { OwnerId: USER_ID } : {},
                days: null,
                limitSize: 500
            });
            const rows = recs || [];
            const out = {};
            (this.recordTypeTabs || []).forEach((t) => {
                const want = t.criteria ? t.criteria[this.countField] : undefined;
                out[t.key] = rows.filter((r) => {
                    if (want !== undefined && r[this.countField] !== want) return false;
                    if (t.filter === 'open' && r.IsConverted) return false;
                    if (t.filter === 'converted' && !r.IsConverted) return false;
                    return true;
                }).length;
            });
            out._total = rows.length;
            out._max = rows.length >= 500;
            this.counts = out;
            this.countsError = undefined;
        } catch (e) {
            this.counts = undefined;
            this.countsError = errorText(e); // CM-MSG-4
        }
    }
    get showRefresh() {
        return !this.hideRefresh;
    }
    get showEmptyAll() {
        return !!this.emptyAllText && !!this.counts && this.counts._total === 0 && !this.search;
    }
    async load(force) {
        const key = this.queryKey;
        this.limit = PAGE;
        if (!force && this.cache.has(key)) {
            this.rows = this.cache.get(key);
            return;
        }
        const filter = this.listView ? (this.listViews.find((v) => v.key === this.listView) || {}).filter : this.tab.filter;
        this.loading = true;
        try {
            const recs = await getRecords({
                objectApiName: this.objectApiName,
                fields: this.fields,
                recordTypes: this.tab.rts || [],
                search: this.search,
                filter: filter || null,
                criteria: this.queryCriteria,
                days: this.days ? Number(this.days) : null,
                limitSize: 200
            });
            // 10-12-2026: the list settings changed while loading (e.g. columns arrived): load again, not leave it empty
            if (key !== this.queryKey) {
                this.load();
                return;
            }
            const rows = (recs || []).map((r) => {
                const row = { Id: r.Id, Name: r.Name };
                this.fields.forEach((f) => {
                    row[flat(f)] = pick(r, f);
                });
                return row;
            });
            this.cache.set(key, rows);
            this.rows = rows;
        } catch (e) {
            this.toast('Could not load', errorText(e), 'error');
            this.rows = [];
        } finally {
            if (key === this.queryKey) this.loading = false;
        }
    }
    @api
    refresh() {
        if (this.panelOnly) return Promise.resolve();
        this.cache = new Map();
        this.loadCounts();
        return this.load(true);
    }

    // ------------------------------------------------------------------ table

    get tableColumns() {
        const cols = this.activeColumns.map((c, i) => {
            if (i === 0 && c.field === 'Name') {
                return {
                    label: c.label,
                    fieldName: 'Name',
                    type: 'button',
                    initialWidth: c.initialWidth || 240,
                    sortable: true,
                    typeAttributes: { label: { fieldName: 'Name' }, name: 'open', variant: 'base', title: 'Open details' }
                };
            }
            // 22-12-2026 (CM-ACC-007): url columns show a link and edit as text (cmDatatable webUrl)
            const col = { label: c.label, fieldName: flat(c.field), type: c.type === 'url' ? 'webUrl' : c.type || 'text', sortable: true, editable: !this.isReadOnly && !!c.editable && !c.field.includes('.') };
            if (c.initialWidth) col.initialWidth = c.initialWidth;
            if (c.type === 'date') col.typeAttributes = { day: '2-digit', month: 'short', year: 'numeric' };
            if (c.type === 'date-local') col.typeAttributes = { day: '2-digit', month: 'short', year: 'numeric' };
            return col;
        });
        const actions = [{ label: 'Open details', name: 'open' }, { label: 'Open in Salesforce', name: 'sf' }];
        if ((this.jobRecordTypes || []).length) actions.unshift({ label: 'Job 360', name: 'job' });
        (this.rowActions || []).forEach((a) => actions.push(a));
        cols.push({ type: 'action', typeAttributes: { rowActions: actions } });
        return cols;
    }
    get shownRows() {
        return this.sortedRows.slice(0, this.limit);
    }
    /** Part 1: column sort (numbers and dates compare as values, text without case; blanks last) */
    get sortedRows() {
        const rows = this.filteredRows;
        const f = this.sortField;
        if (!f) return rows;
        const dir = this.sortDir === 'desc' ? -1 : 1;
        return [...rows].sort((a, b) => {
            const x = a[f];
            const y = b[f];
            const xb = x === null || x === undefined || x === '';
            const yb = y === null || y === undefined || y === '';
            if (xb || yb) return xb && yb ? 0 : xb ? 1 : -1;
            if (typeof x === 'number' && typeof y === 'number') return (x - y) * dir;
            return String(x).localeCompare(String(y), undefined, { numeric: true, sensitivity: 'base' }) * dir;
        });
    }
    get hasRows() {
        return (this.rows || []).length > 0;
    }
    get countText() {
        const n = (this.rows || []).length;
        const base = n >= 200 ? '200+ records (newest first) - search to narrow' : n + (n === 1 ? ' record' : ' records');
        if (!this.hasCmFilters) return base;
        const m = this.filteredRows.length;
        return m + ' of ' + base + ' match your filters';
    }
    get moreText() {
        const left = (this.rows || []).length - this.limit;
        return left > 0 ? 'Show more (' + left + ' left)' : '';
    }
    showMore() {
        this.limit += PAGE;
    }
    get isEmpty() {
        return !this.loading && this.rows && this.rows.length === 0;
    }
    isJobRow(row) {
        return (this.jobRecordTypes || []).includes(row.RecordType_DeveloperName);
    }
    handleRowAction(event) {
        const action = event.detail.action.name;
        const row = event.detail.row;
        if (action === 'open') {
            if (this.isJobRow(row)) this.openJob(row);
            else this.openDrawer(row);
        } else if (action === 'job') {
            if (this.isJobRow(row)) this.openJob(row);
            else this.toast('Not a job', 'Job 360 is for Resourcing opportunities. Opening the details instead.', 'info');
            if (!this.isJobRow(row)) this.openDrawer(row);
        } else if (action === 'sf') {
            this.navTo(row.Id);
        } else {
            this.dispatchEvent(new CustomEvent('customaction', { detail: { action, row } }));
        }
    }
    openJob(row) {
        this.dispatchEvent(new CustomEvent('openjob', { detail: { jobId: row.Id, jobName: row.Name } }));
    }
    async handleSave(event) {
        const drafts = event.detail.draftValues || [];
        try {
            // 22-12-2026 (CM-ACC-007): a website typed without https:// is saved like the New form does
            const urls = new Set(this.tableColumns.filter((c) => c.type === 'webUrl').map((c) => c.fieldName));
            const fix = (d) => {
                const f = { ...d };
                Object.keys(f).forEach((k) => {
                    if (urls.has(k)) f[k] = withScheme(f[k]);
                });
                return f;
            };
            await Promise.all(drafts.map((d) => updateRecord({ fields: fix(d) })));
            this.toast('Saved', drafts.length + (drafts.length === 1 ? ' record' : ' records') + ' updated.', 'success');
            this.draftValues = [];
            await this.refresh();
        } catch (e) {
            this.toast('Could not save', errorText(e), 'error');
        }
    }

    // ------------------------------------------------------------------ board (any object, grouped by a picklist)

    get boardRtId() {
        if (!this.canBoard) return undefined;
        const rts = this.tab.rts || [];
        if (rts.length === 1) {
            const rt = this.rtList.find((r) => r.devName === rts[0]);
            if (rt) return rt.id;
        }
        return this.defaultRtId;
    }
    @wire(getPicklistValues, { recordTypeId: '$boardRtId', fieldApiName: '$boardFieldPath' })
    boardValues;

    get boardFieldLabel() {
        const o = this.boardFieldOptions.find((x) => x.value === this.boardField);
        return o ? o.label : '';
    }
    get boardColumns() {
        const field = this.boardField;
        const values = this.boardValues && this.boardValues.data ? this.boardValues.data.values.map((v) => ({ value: v.value, label: v.label })) : [];
        if (!values.length) return [];
        const rows = this.filteredRows;
        // 11-12-2026: a tab that mixes record types (e.g. Opportunities - All) shows only the values its records have,
        // plus a column for every value that is not in this record type's list (no more 23 records hidden in "No value")
        const mixed = (this.rtList || []).length > 1 && !(this.tab.rts && this.tab.rts.length === 1);
        const cols = mixed ? values.filter((v) => rows.some((r) => r[field] === v.value)) : values.slice();
        const listed = new Set(values.map((v) => v.value));
        const extra = [];
        rows.forEach((r) => {
            const x = r[field];
            if (x !== null && x !== undefined && x !== '' && !listed.has(x) && !extra.includes(x)) extra.push(x);
        });
        extra.forEach((x) => cols.push({ value: x, label: x }));
        const known = new Set(cols.map((v) => v.value));
        if (rows.some((r) => !known.has(r[field]))) cols.push({ value: '', label: 'No value' });
        return cols.map((v) => {
            const all = rows.filter((r) => (v.value === '' ? !known.has(r[field]) : r[field] === v.value));
            return {
                key: v.value || '_none',
                value: v.value,
                label: v.label,
                count: all.length,
                cards: all.slice(0, BOARD_PAGE).map((r) => ({
                    ...r,
                    meta: this.cardMeta(r),
                    cls: 'cm-ws-card' + (r.Is_On_Hold__c ? ' is-hold' : '')
                })),
                more: all.length > BOARD_PAGE ? all.length - BOARD_PAGE + ' more - use the table' : '',
                cls: 'cm-ws-col' + (/^Closed/.test(v.value) ? ' is-closed' : '')
            };
        });
    }
    /** a short line under the card's name: Account and close date for opportunities, else the next two columns */
    cardMeta(r) {
        if (this.objectApiName === 'Opportunity') return [r.Account_Name, r.CloseDate ? 'closes ' + r.CloseDate : null].filter(Boolean).join(' · ');
        return this.activeColumns
            .slice(1)
            .filter((c) => c.field !== this.boardField)
            .map((c) => r[flat(c.field)])
            .filter((v) => v !== null && v !== undefined && v !== '')
            .slice(0, 2)
            .join(' · ');
    }
    get hasBoard() {
        return this.boardColumns.length > 0;
    }
    dragStart(event) {
        this._dragId = event.currentTarget.dataset.id;
        event.dataTransfer.setData('text/plain', this._dragId);
    }
    dragOver(event) {
        event.preventDefault();
    }
    async drop(event) {
        event.preventDefault();
        const value = event.currentTarget.dataset.stage;
        const field = this.boardField;
        const id = this._dragId;
        const row = (this.rows || []).find((r) => r.Id === id);
        if (!row || !field || row[field] === value) return;
        if (this.isReadOnly) {
            this.toast('Read-only', 'These records cannot be changed here.', 'info');
            return;
        }
        if (value === '') {
            this.toast('Pick a value', 'Drag the card to a column with a value.', 'info');
            return;
        }
        if (this.isStageBoard) {
            if (row.Is_On_Hold__c) {
                this.toast('On hold', 'Release the job from hold before moving its stage.', 'warning');
                return;
            }
            if (/^Closed/.test(value) || /^Closed/.test(row.StageName)) {
                this.toast('Use the record', 'Close or reopen from the job or record page, so the reason is captured.', 'info');
                return;
            }
        }
        if (this.objectApiName === 'Lead' && row.IsConverted) {
            this.toast('Converted', 'A converted lead cannot be changed.', 'info');
            return;
        }
        try {
            await updateRecord({ fields: { Id: id, [field]: value } });
            this.toast(this.boardFieldLabel + ' changed', row.Name + ' → ' + value, 'success');
            await this.refresh();
        } catch (e) {
            this.toast('Could not change ' + this.boardFieldLabel.toLowerCase(), errorText(e), 'error');
        }
    }
    openCard(event) {
        const row = (this.rows || []).find((r) => r.Id === event.currentTarget.dataset.id);
        if (!row) return;
        if (this.isJobRow(row)) this.openJob(row);
        else this.openDrawer(row);
    }

    // ------------------------------------------------------------------ + New

    get newRtOptions() {
        const allowed = this.tab.rts || [];
        return this.rtList
            .filter((r) => r.available && (!allowed.length || allowed.includes(r.devName)))
            .map((r) => ({ label: r.name, value: r.id }));
    }
    // CM-F1: the create layout of the chosen record type, without the Record Type field (UI API create defaults)
    @wire(getRecordCreateDefaults, { objectApiName: '$newObject', recordTypeId: '$newRtForWire' })
    newDefaults;
    get newObject() {
        return this.newOpen ? this.objectApiName : undefined;
    }
    get newRtForWire() {
        return this.newRtId || MASTER_RT;
    }
    get newLoading() {
        return !this.newDefaults || (!this.newDefaults.data && !this.newDefaults.error);
    }
    get newSections() {
        const d = this.newDefaults && this.newDefaults.data;
        if (!d || !d.layout) {
            // layout not available: at least the name, so a record can still be created
            return this.newDefaults && this.newDefaults.error ? [{ key: 's0', heading: '', fields: [{ key: 'Name', name: 'Name', required: true }] }] : [];
        }
        const seen = new Set();
        return (d.layout.sections || [])
            .map((s, i) => {
                const fields = [];
                (s.layoutRows || []).forEach((row) =>
                    (row.layoutItems || []).forEach((item) => {
                        if (!item.editableForNew) return;
                        (item.layoutComponents || []).forEach((c) => {
                            if (c.componentType !== 'Field' || !c.apiName || c.apiName === 'RecordTypeId' || seen.has(c.apiName)) return;
                            seen.add(c.apiName);
                            fields.push({ key: c.apiName, name: c.apiName, required: item.required === true });
                        });
                    })
                );
                return { key: 's' + i, heading: s.useHeading ? s.heading : '', fields };
            })
            .filter((s) => s.fields.length > 0);
    }
    get singleRtName() {
        const opts = this.newRtOptions;
        return opts.length === 1 ? opts[0].label : '';
    }
    newError() {
        // lightning-messages shows the server's message in the form; nothing else to do
    }
    get newKeyed() {
        return [{ key: this.newRtId || 'master', rtId: this.newRtId }];
    }
    get needsRtPick() {
        return this.newRtOptions.length > 1;
    }
    get hasRtTypes() {
        return this.rtList.length > 0;
    }
    openNew() {
        const opts = this.newRtOptions;
        this.newRtId = opts.length ? opts[0].value : undefined;
        this.newOpen = true;
    }
    closeNew() {
        this.newOpen = false;
    }
    handleNewRt(event) {
        this.newRtId = event.detail.value;
    }
    async newSaved(event) {
        this.newOpen = false;
        this.toast('Created', 'The new record was saved and added to this list.', 'success');
        await this.refresh();
        const id = event.detail && event.detail.id;
        if (id) this.openDrawer({ Id: id, Name: (event.detail.fields && event.detail.fields.Name && event.detail.fields.Name.value) || 'New record' });
    }

    // ------------------------------------------------------------------ drawer

    openDrawer(row) {
        this.drawerId = row.Id;
        this.drawerName = row.Name;
        this.drawerRow = row;
        this.drawerTab = 'details';
        this.related = undefined;
    }
    closeDrawer() {
        const id = this.drawerId;
        this.drawerId = undefined;
        this.related = undefined;
        if (id) this.dispatchEvent(new CustomEvent('drawerclose', { detail: { recordId: id } }));
    }
    get drawerTabs() {
        return DRAWER_TABS.map((t) => ({ ...t, cls: 'cm-ws-dtab' + (t.key === this.drawerTab ? ' is-on' : '') }));
    }
    handleDrawerTab(event) {
        this.drawerTab = event.currentTarget.dataset.key;
        // lazy: the recruiting lists and activities load when Related or Activity is first opened; Chatter loads itself
        if ((this.drawerTab === 'related' || this.drawerTab === 'activity') && !this.related) this.loadRelated();
    }
    async loadRelated() {
        const id = this.drawerId;
        this.relatedLoading = true;
        try {
            const r = await getRelated({ recordId: id });
            if (id !== this.drawerId) return;
            this.related = r;
        } catch (e) {
            this.toast('Could not load', errorText(e), 'error');
        } finally {
            this.relatedLoading = false;
        }
    }
    get isDetails() {
        return this.drawerTab === 'details';
    }
    get isRelated() {
        return this.drawerTab === 'related';
    }
    get isActivity() {
        return this.drawerTab === 'activity';
    }
    get isChatter() {
        return this.drawerTab === 'chatter';
    }
    // CM-F1b: the drawer edit form saved, so the list shows the new values
    drawerSaved() {
        this.refresh();
    }
    get sections() {
        return this.related ? this.related.sections.map((s) => ({ ...s, rows: s.rows.map((r) => ({ ...r, when: fmtWhen(r.whenOn) })), empty: s.rows.length === 0 })) : [];
    }
    get hasSections() {
        return this.sections.length > 0;
    }
    /** CM-R4: the newest 10 emails on the record (subject, incoming / outgoing, to address, date) */
    get emailRows() {
        return this.related && this.related.emails ? this.related.emails.map((r) => ({ ...r, when: fmtWhen(r.whenOn) })) : [];
    }
    get noEmails() {
        return this.emailRows.length === 0;
    }
    get activityRows() {
        return this.related ? this.related.activity.map((r) => ({ ...r, when: fmtWhen(r.whenOn) })) : [];
    }
    get hasActivity() {
        return this.activityRows.length > 0;
    }
    /**
     * Part 1: like the standard activity timeline - Upcoming & overdue (open tasks, events from now on, soonest first)
     * and Past (completed tasks, past events, newest first).
     */
    isUpcoming(r) {
        const isEvent = (r.sub || '').startsWith('Event');
        if (isEvent) return r.whenOn && new Date(r.whenOn).getTime() >= Date.now();
        return r.status !== 'Completed';
    }
    get upcomingRows() {
        return this.activityRows
            .filter((r) => this.isUpcoming(r))
            .map((r) => ({ ...r, overdue: !(r.sub || '').startsWith('Event') && r.whenOn && new Date(r.whenOn).getTime() < Date.now() - 86400000 }))
            .sort((a, b) => new Date(a.whenOn || 0) - new Date(b.whenOn || 0));
    }
    get pastRows() {
        return this.activityRows.filter((r) => !this.isUpcoming(r)).sort((a, b) => new Date(b.whenOn || 0) - new Date(a.whenOn || 0));
    }
    get noUpcoming() {
        return this.upcomingRows.length === 0;
    }
    get noPast() {
        return this.pastRows.length === 0;
    }
    get drawerIsJob() {
        return this.drawerRow && this.isJobRow(this.drawerRow);
    }
    drawerJob360() {
        this.openJob(this.drawerRow);
        this.closeDrawer();
    }
    drawerOpenSf() {
        this.navTo(this.drawerId);
    }
    openRelatedItem(event) {
        this.navTo(event.currentTarget.dataset.id);
    }
    get isWho() {
        return this.objectApiName === 'Lead' || this.objectApiName === 'Contact';
    }
    newTask() {
        this.newActivity('Task', {});
    }
    logCall() {
        this.newActivity('Task', { Subject: 'Call', TaskSubtype: 'Call', Status: 'Completed' });
    }
    newEvent() {
        this.newActivity('Event', {});
    }
    newActivity(objectApiName, extra) {
        const defaults = { ...extra };
        if (this.isWho) defaults.WhoId = this.drawerId;
        else defaults.WhatId = this.drawerId;
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName, actionName: 'new' },
            state: { defaultFieldValues: encodeDefaultFieldValues(defaults), navigationLocation: 'RELATED_LIST' }
        });
    }
    /** Part 1: email from the record, through the standard Send Email action with this record as "Related To". */
    sendEmail() {
        this[NavigationMixin.Navigate]({
            type: 'standard__quickAction',
            attributes: { apiName: 'Global.SendEmail' },
            state: { recordId: this.drawerId }
        });
    }

    // ------------------------------------------------------------------ helpers

    navTo(recordId) {
        if (!recordId) return;
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId, actionName: 'view' } });
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}