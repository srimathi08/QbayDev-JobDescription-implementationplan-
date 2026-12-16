import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getSowContext from '@salesforce/apex/CmSowController.getSowContext';

const FLOW = 'SOW_new_Screen';

/**
 * CM-F11: Statement of Work for a job, shown in Job 360 and in Offer and joining.
 * "Create SOW" appears when the job is Closed Won or someone on its lineup is Selected / Joined (or has a joining date).
 * It opens the existing SOW_new_Screen flow (unchanged) with its sowRecord input filled in:
 * customer, job, project name, status Draft and up to five placed candidates as Resource 1-5.
 */
export default class CmJobSow extends NavigationMixin(LightningElement) {
    _jobId;
    ctx;
    loading = false;
    flowOpen = false;

    @api
    get jobId() {
        return this._jobId;
    }
    set jobId(v) {
        if (v === this._jobId) return;
        this._jobId = v;
        this.load();
    }

    @api
    async refresh() {
        await this.load();
    }

    async load() {
        const id = this._jobId;
        if (!id) {
            this.ctx = undefined;
            return;
        }
        this.loading = true;
        try {
            const c = await getSowContext({ jobId: id });
            if (id === this._jobId) this.ctx = c;
            this.loadError = undefined;
        } catch (e) {
            this.ctx = undefined;
            // CM-MSG-4: say so with Retry instead of a blank panel
            this.loadError = (e && e.body && e.body.message) || (e && e.message) || 'Unknown error.';
        } finally {
            this.loading = false;
        }
    }

    loadError;
    retry() {
        this.load();
    }
    get show() {
        return !!this.ctx && (this.ctx.canCreate || (this.ctx.sows || []).length > 0);
    }
    get canCreate() {
        return this.ctx && this.ctx.canCreate;
    }
    get sows() {
        return ((this.ctx && this.ctx.sows) || []).map((s) => ({
            ...s,
            when: [fmt(s.startDate), fmt(s.endDate)].filter(Boolean).join(' – '),
            value: s.totalValue !== null && s.totalValue !== undefined ? Number(s.totalValue).toLocaleString('en-IN') : ''
        }));
    }
    get hasSows() {
        return this.sows.length > 0;
    }
    get people() {
        return (this.ctx && this.ctx.people) || [];
    }
    get peopleText() {
        const p = this.people;
        if (!p.length) return this.ctx && this.ctx.won ? 'Job won · no joined candidate on the lineup yet' : '';
        return 'Resources: ' + p.map((x) => x.name + (x.status ? ' (' + x.status + ')' : '')).join(', ');
    }
    get flowName() {
        return FLOW;
    }
    get flowInputs() {
        const c = this.ctx || {};
        const rec = {
            Name: ((c.jobName || 'Job') + ' - SOW').slice(0, 80),
            Project_Name__c: (c.jobName || '').slice(0, 255),
            Opportunity_Name__c: c.jobId,
            Status__c: 'Draft',
            Sow_Date__c: new Date().toISOString().slice(0, 10)
        };
        if (c.accountId) rec.Customer__c = c.accountId;
        this.people.slice(0, 5).forEach((p, i) => {
            rec['Resource_' + (i + 1) + '__c'] = p.id;
        });
        const joins = this.people.map((p) => p.joiningDate).filter(Boolean).sort();
        if (joins.length) rec.Start_Date__c = joins[0];
        return [
            { name: 'recordId', type: 'String', value: c.jobId },
            { name: 'sowRecord', type: 'SObject', value: rec }
        ];
    }

    openFlow() {
        this.flowOpen = true;
    }
    closeFlow() {
        this.flowOpen = false;
    }
    handleFlowStatus(event) {
        const s = event.detail && event.detail.status;
        if (s === 'FINISHED' || s === 'FINISHED_SCREEN') {
            this.flowOpen = false;
            this.dispatchEvent(new ShowToastEvent({ title: 'SOW saved', variant: 'success' }));
            this.load();
        }
    }
    /**
     * CM-NAV (15-12-2026): ask the Candidate Matching page to open the record inside the tab (panel = its details
     * panel). Returns false when nobody handled it (component used outside the tab): the caller then opens the
     * standard record page as before.
     */
    openInTab(recordId, panel) {
        const ask = new CustomEvent('openrecord', { detail: { recordId, panel: !!panel }, bubbles: true, composed: true, cancelable: true });
        this.dispatchEvent(ask);
        return ask.defaultPrevented;
    }
    openSow(event) {
        const recordId = event.currentTarget.dataset.id;
        // the SOW's own details panel (opening "its job" would just reopen this Job 360)
        if (this.openInTab(recordId, true)) return;
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId, objectApiName: 'SOW__c', actionName: 'view' } });
    }
}

function fmt(d) {
    if (!d) return '';
    try {
        return new Date(d + 'T00:00:00').toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' });
    } catch (e) {
        return d;
    }
}