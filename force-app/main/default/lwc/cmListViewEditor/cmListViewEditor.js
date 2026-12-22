import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { getObjectInfo } from 'lightning/uiObjectInfoApi';
import { getListInfoByName, getListObjectInfo, createListInfo, updateListInfoByName, deleteListInfo } from 'lightning/uiListsApi';

const TITLES = {
    new: 'New list view',
    clone: 'Clone list view',
    rename: 'Rename list view',
    sharing: 'Sharing settings',
    fields: 'Select fields to display',
    filters: 'Filters',
    delete: 'Delete list view'
};
const OPERATORS = [
    { label: 'equals', value: 'Equals' },
    { label: 'not equal to', value: 'NotEqual' },
    { label: 'less than', value: 'LessThan' },
    { label: 'greater than', value: 'GreaterThan' },
    { label: 'less or equal', value: 'LessOrEqual' },
    { label: 'greater or equal', value: 'GreaterOrEqual' },
    { label: 'contains', value: 'Contains' },
    { label: 'does not contain', value: 'NotContain' },
    { label: 'starts with', value: 'StartsWith' },
    { label: 'includes', value: 'Includes' },
    { label: 'excludes', value: 'Excludes' }
];
const NO_COLUMN_TYPES = new Set(['Address', 'Location', 'Base64', 'EncryptedString', 'ComplexValue']);

function errorText(e) {
    if (!e) return 'Unknown error';
    if (Array.isArray(e.body) && e.body.length) return e.body.map((x) => x.message).join(' ');
    if (e.body && e.body.message) return e.body.message;
    if (e.body && e.body.output && e.body.output.errors && e.body.output.errors.length) return e.body.output.errors[0].message;
    return e.message || String(e);
}
/** list view API name from a label, as the standard New dialog does: letters, digits and single underscores */
function apiFromLabel(label) {
    let s = (label || '')
        .trim()
        .replace(/[^A-Za-z0-9]+/g, '_')
        .replace(/^_+|_+$/g, '')
        .replace(/_+/g, '_');
    if (s && !/^[A-Za-z]/.test(s)) s = 'X' + s;
    return s.slice(0, 40).replace(/_+$/, '');
}
let rowSeq = 0;

/**
 * 10-12-2026: the list view controls of the standard list (gear menu) inside Candidate Matching, through the
 * UI API list functions: New, Clone, Rename, Sharing settings (only me / all users), Select fields to display,
 * Filters (scope, field conditions, filter logic) and Delete. Salesforce applies its own rules - a user can only
 * change the views they may edit, and public views need the "Manage Public List Views" permission.
 * Call open(mode); events: changed { apiName, deleted }.
 */
export default class CmListViewEditor extends LightningElement {
    @api objectApiName;
    @api listViewApiName;

    mode;
    busy = false;
    label = '';
    apiName = '';
    apiTouched = false;
    visibility = 'Private';
    columns = [];
    scope = 'everything';
    filters = [];
    logic = '';

    info;
    @wire(getListInfoByName, { objectApiName: '$objectApiName', listViewApiName: '$listViewApiName' })
    handleInfo(result) {
        this.info = result;
        if (result.data && this._pending) {
            const m = this._pending;
            this._pending = undefined;
            this.open(m);
        }
    }
    @wire(getObjectInfo, { objectApiName: '$objectApiName' })
    objectInfo;
    @wire(getListObjectInfo, { objectApiName: '$objectApiName' })
    listObjectInfo;

    get current() {
        return this.info && this.info.data ? this.info.data : undefined;
    }

    /** opens the dialog for one control: new, clone, rename, sharing, fields, filters, delete */
    @api
    open(mode) {
        const c = this.current;
        if (mode !== 'new' && !c) {
            // the view is still loading (e.g. right after New): open when it arrives
            if (this.listViewApiName) this._pending = mode;
            else this.toast('Pick a list view', 'Choose one of your list views first.', 'info');
            return;
        }
        this._pending = undefined;
        this.mode = mode;
        this.apiTouched = false;
        if (mode === 'new') {
            this.label = '';
            this.apiName = '';
            this.visibility = 'Private';
        } else if (mode === 'clone') {
            this.label = 'Copy of ' + c.label;
            this.apiName = apiFromLabel(this.label);
            this.visibility = 'Private';
        } else {
            this.label = c.label;
            this.visibility = c.visibility || 'Private';
        }
        if (c) {
            this.columns = (c.displayColumns || []).map((x) => x.fieldApiName);
            this.scope = c.scope && c.scope.apiName ? c.scope.apiName : 'everything';
            this.filters = (c.filteredByInfo || []).map((f) => ({
                key: 'f' + rowSeq++,
                field: f.fieldApiName,
                operator: f.operator,
                value: (f.operandLabels || []).join(', ')
            }));
            this.logic = c.filterLogicString || '';
        } else {
            this.columns = [];
            this.scope = 'everything';
            this.filters = [];
            this.logic = '';
        }
        if (mode === 'filters' && this.filters.length === 0) this.addFilter();
    }
    close() {
        this.mode = undefined;
    }

    // ------------------------------------------------------------------ view

    get isOpen() {
        return !!this.mode;
    }
    get title() {
        return TITLES[this.mode] || '';
    }
    get showName() {
        return this.mode === 'new' || this.mode === 'clone' || this.mode === 'rename';
    }
    get showApi() {
        return this.mode === 'new' || this.mode === 'clone';
    }
    get showVisibility() {
        return this.mode === 'new' || this.mode === 'clone' || this.mode === 'sharing';
    }
    get isFields() {
        return this.mode === 'fields';
    }
    get isFilters() {
        return this.mode === 'filters';
    }
    get isDelete() {
        return this.mode === 'delete';
    }
    get sharedNote() {
        return this.visibility === 'Shared' ? 'This view is shared with certain groups. Change the groups in the standard list (Open in standard list).' : '';
    }
    get visibilityOptions() {
        const o = [
            { label: 'Only I can see this list view', value: 'Private' },
            { label: 'All users can see this list view', value: 'Public' }
        ];
        if (this.visibility === 'Shared') o.push({ label: 'Shared with certain groups', value: 'Shared' });
        return o;
    }
    get saveLabel() {
        return this.isDelete ? 'Delete' : 'Save';
    }
    get saveCls() {
        return 'cm-btn ' + (this.isDelete ? 'cm-lve-del' : 'cm-btn-main');
    }
    get deleteText() {
        return this.current ? 'Delete the list view "' + this.current.label + '"? This cannot be undone.' : '';
    }

    get fieldOptions() {
        const d = this.objectInfo && this.objectInfo.data;
        const opts = [];
        if (d) {
            Object.values(d.fields).forEach((f) => {
                if (NO_COLUMN_TYPES.has(f.dataType)) return;
                if (f.dataType === 'Reference' && f.relationshipName) {
                    const target = f.relationshipName === 'Owner' ? 'Owner.Alias' : f.relationshipName + '.Name';
                    opts.push({ label: f.label.replace(/ ID$/, ''), value: target });
                } else {
                    opts.push({ label: f.label, value: f.apiName });
                }
            });
        }
        // keep the view's current columns even when they are not plain fields (e.g. Owner.Alias)
        const known = new Set(opts.map((o) => o.value));
        ((this.current && this.current.displayColumns) || []).forEach((c) => {
            if (!known.has(c.fieldApiName)) opts.push({ label: c.label, value: c.fieldApiName });
        });
        return opts.sort((a, b) => a.label.localeCompare(b.label));
    }
    get filterFieldOptions() {
        const d = this.objectInfo && this.objectInfo.data;
        if (!d) return [];
        return Object.values(d.fields)
            .filter((f) => f.filterable !== false && !NO_COLUMN_TYPES.has(f.dataType))
            .map((f) => ({ label: f.label, value: f.apiName }))
            .sort((a, b) => a.label.localeCompare(b.label));
    }
    get operatorOptions() {
        return OPERATORS;
    }
    get scopeOptions() {
        const d = this.listObjectInfo && this.listObjectInfo.data;
        const scopes = d && d.availableScopes && d.availableScopes.length ? d.availableScopes : null;
        if (scopes) return scopes.map((s) => ({ label: s.label, value: s.apiName }));
        return [
            { label: 'All records', value: 'everything' },
            { label: 'My records', value: 'mine' }
        ];
    }
    get filterRows() {
        return this.filters.map((f, i) => ({ ...f, n: i + 1, label: 'Filter ' + (i + 1) }));
    }
    get hasFilters() {
        return this.filters.length > 0;
    }

    // ------------------------------------------------------------------ inputs

    handleLabel(event) {
        this.label = event.target.value;
        if (this.showApi && !this.apiTouched) this.apiName = apiFromLabel(this.label);
    }
    handleApi(event) {
        this.apiTouched = true;
        this.apiName = event.target.value;
    }
    handleVisibility(event) {
        this.visibility = event.detail.value;
    }
    handleColumns(event) {
        this.columns = event.detail.value;
    }
    handleScope(event) {
        this.scope = event.detail.value;
    }
    handleLogic(event) {
        this.logic = event.target.value;
    }
    addFilter() {
        this.filters = [...this.filters, { key: 'f' + rowSeq++, field: undefined, operator: 'Equals', value: '' }];
    }
    removeFilter(event) {
        const k = event.currentTarget.dataset.key;
        this.filters = this.filters.filter((f) => f.key !== k);
    }
    handleFilter(event) {
        const k = event.target.dataset.key;
        const part = event.target.dataset.part;
        const v = event.detail && event.detail.value !== undefined ? event.detail.value : event.target.value;
        this.filters = this.filters.map((f) => (f.key === k ? { ...f, [part]: v } : f));
    }

    // ------------------------------------------------------------------ save

    filterInput() {
        return this.filters
            .filter((f) => f.field && f.operator)
            .map((f) => ({
                fieldApiName: f.field,
                operator: f.operator,
                operandLabels: (f.value || '')
                    .split(',')
                    .map((s) => s.trim())
                    .filter(Boolean)
            }));
    }
    validate() {
        if (this.showName && !(this.label || '').trim()) return 'Enter a list name.';
        if (this.showApi && !/^[A-Za-z][A-Za-z0-9_]{0,39}$/.test(this.apiName || '')) {
            return 'The API name must start with a letter and use only letters, numbers and underscores (40 characters at most).';
        }
        if (this.showApi && /__/.test(this.apiName)) return 'The API name cannot contain two underscores in a row.';
        if (this.isFields && this.columns.length === 0) return 'Pick at least one field.';
        if (this.isFilters) return this.filterProblem();
        return '';
    }
    /** 22-12-2026 (CM-LST-012): say what is wrong before Salesforce answers "Something's not right with your input". */
    filterProblem() {
        const used = this.filters.filter((f) => f.field && f.operator);
        const logic = (this.logic || '').trim();
        if (!logic) return '';
        if (!/^[0-9\s()]*((AND|OR|NOT)[0-9\s()]*)*$/i.test(logic)) {
            return 'Filter logic can use only filter numbers, AND, OR, NOT and brackets, for example "1 AND (2 OR 3)".';
        }
        const n = used.length;
        const nums = (logic.match(/\d+/g) || []).map(Number);
        const wrong = nums.find((x) => x < 1 || x > n);
        if (wrong !== undefined) {
            return 'Filter logic uses filter ' + wrong + ', but there ' + (n === 1 ? 'is only 1 filter' : 'are only ' + n + ' filters') + '.';
        }
        const unused = [];
        for (let i = 1; i <= n; i++) if (!nums.includes(i)) unused.push(i);
        if (unused.length) return 'Filter logic must use every filter: add filter ' + unused.join(', ') + '.';
        let depth = 0;
        for (const ch of logic) {
            depth += ch === '(' ? 1 : ch === ')' ? -1 : 0;
            if (depth < 0) break;
        }
        if (depth !== 0) return 'Filter logic has a bracket that is not closed.';
        return '';
    }
    async save() {
        const problem = this.validate();
        if (problem) {
            this.toast('Check the form', problem, 'warning');
            return;
        }
        const base = { objectApiName: this.objectApiName };
        const c = this.current;
        this.busy = true;
        try {
            let apiName = this.listViewApiName;
            let deleted = false;
            if (this.mode === 'new') {
                await createListInfo({ ...base, listViewApiName: this.apiName, label: this.label.trim(), visibility: this.visibility });
                apiName = this.apiName;
            } else if (this.mode === 'clone') {
                const input = { ...base, listViewApiName: this.apiName, label: this.label.trim(), visibility: this.visibility };
                input.displayColumns = (c.displayColumns || []).map((x) => x.fieldApiName);
                if (c.filteredByInfo && c.filteredByInfo.length) {
                    input.filteredByInfo = c.filteredByInfo.map((f) => ({ fieldApiName: f.fieldApiName, operator: f.operator, operandLabels: f.operandLabels || [] }));
                }
                if (c.filterLogicString) input.filterLogicString = c.filterLogicString;
                if (c.scope && c.scope.apiName) input.scope = { apiName: c.scope.apiName };
                await createListInfo(input);
                apiName = this.apiName;
            } else if (this.mode === 'rename') {
                await updateListInfoByName({ ...base, listViewApiName: apiName, label: this.label.trim() });
            } else if (this.mode === 'sharing') {
                await updateListInfoByName({ ...base, listViewApiName: apiName, visibility: this.visibility });
            } else if (this.mode === 'fields') {
                await updateListInfoByName({ ...base, listViewApiName: apiName, displayColumns: this.columns });
            } else if (this.mode === 'filters') {
                const logic = (this.logic || '').trim();
                const input = { ...base, listViewApiName: apiName, scope: { apiName: this.scope }, filteredByInfo: this.filterInput() };
                if (logic || c.filterLogicString) input.filterLogicString = logic;
                await updateListInfoByName(input);
            } else if (this.mode === 'delete') {
                await deleteListInfo({ ...base, listViewApiName: apiName });
                deleted = true;
            }
            const done = { new: 'List view created', clone: 'List view cloned', delete: 'List view deleted' }[this.mode] || 'List view saved';
            this.toast(done, '', 'success');
            const wasNew = this.mode === 'new';
            this.mode = undefined;
            this.dispatchEvent(new CustomEvent('changed', { detail: { apiName, deleted, created: wasNew } }));
        } catch (e) {
            this.toast('Could not save the list view', errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}