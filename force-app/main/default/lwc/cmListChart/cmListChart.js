import { LightningElement, api } from 'lwc';

const MAX_BARS = 15;

/**
 * 10-12-2026: the list view chart inside Candidate Matching. Groups the list's rows by a field
 * (Stage, Status, Type, Owner ...) and shows a bar per value with the record count, or the sum of a number field
 * (Amount ...). Click a bar to filter the list to that value (event barclick { field, value }).
 * rows: plain objects keyed by field; groupOptions / measureOptions: [{ label, value }].
 */
export default class CmListChart extends LightningElement {
    @api rows = [];
    @api groupOptions = [];
    @api measureOptions = [];
    @api
    get groupBy() {
        return this._group;
    }
    set groupBy(v) {
        if (v && !this._group) this._group = v;
    }
    _group;
    measure = 'count';

    get group() {
        const opts = (this.groupOptions || []).map((o) => o.value);
        return this._group && opts.includes(this._group) ? this._group : opts[0];
    }
    get measureItems() {
        return [{ label: 'Record count', value: 'count' }].concat(
            (this.measureOptions || []).map((o) => ({ label: 'Sum of ' + o.label, value: o.value }))
        );
    }
    get hasMeasures() {
        return (this.measureOptions || []).length > 0;
    }
    handleGroup(event) {
        this._group = event.detail.value;
    }
    handleMeasure(event) {
        this.measure = event.detail.value;
    }
    get bars() {
        const g = this.group;
        if (!g) return [];
        const m = this.measure;
        const totals = new Map();
        (this.rows || []).forEach((r) => {
            const raw = r[g];
            const k = raw === null || raw === undefined || raw === '' ? '(blank)' : String(raw);
            const add = m === 'count' ? 1 : Number(r[m]) || 0;
            totals.set(k, (totals.get(k) || 0) + add);
        });
        const list = Array.from(totals.entries()).sort((a, b) => b[1] - a[1]);
        const top = list.slice(0, MAX_BARS);
        if (list.length > MAX_BARS) top.push(['Others', list.slice(MAX_BARS).reduce((s, x) => s + x[1], 0)]);
        const max = top.reduce((s, x) => Math.max(s, x[1]), 0) || 1;
        return top.map(([label, value]) => ({
            key: label,
            label,
            valueText: m === 'count' ? String(value) : Math.round(value).toLocaleString('en-IN'),
            style: 'width:' + Math.max(2, Math.round((value * 100) / max)) + '%',
            clickable: label !== 'Others'
        }));
    }
    get hasBars() {
        return this.bars.length > 0;
    }
    get totalText() {
        const n = (this.rows || []).length;
        return n + (n === 1 ? ' record' : ' records') + ' in the chart';
    }
    clickBar(event) {
        const value = event.currentTarget.dataset.value;
        if (value === 'Others') return;
        this.dispatchEvent(new CustomEvent('barclick', { detail: { field: this.group, value: value === '(blank)' ? '' : value } }));
    }
}
