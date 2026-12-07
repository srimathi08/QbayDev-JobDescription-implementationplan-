import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getConvertInfo from '@salesforce/apex/CmLeadConvertController.getConvertInfo';
import convertLead from '@salesforce/apex/CmLeadConvertController.convertLead';

function errorText(e) {
    if (!e) return 'Unknown error';
    if (e.body && e.body.message) return e.body.message;
    return e.message || String(e);
}

/**
 * CM-03: Convert a lead from the Candidate Matching tab. Defaults = what the org already does for a client's JD:
 * new account = Direct Customer (Customer), contact = External, opportunity = Resourcing at Discovery.
 * The user can pick an existing account that matches the company, and can skip the opportunity.
 * Events: close; converted { accountId, contactId, opportunityId, opportunityName }.
 */
export default class CmLeadConvert extends LightningElement {
    @api leadId;
    info;
    loading = true;
    busy = false;
    accountChoice = 'new';
    createOpp = true;
    oppName = '';

    connectedCallback() {
        this.load();
    }
    async load() {
        this.loading = true;
        try {
            this.info = await getConvertInfo({ leadId: this.leadId });
            this.oppName = this.info.opportunityName || '';
            // an exact company match is the likely client: suggest it, the user can still choose "new"
            const exact = (this.info.accounts || []).find((a) => (a.name || '').toLowerCase() === (this.info.company || '').toLowerCase());
            this.accountChoice = exact ? exact.id : 'new';
        } catch (e) {
            this.toast('Could not read the lead', errorText(e), 'error');
            this.close();
        } finally {
            this.loading = false;
        }
    }
    get title() {
        return this.info ? 'Convert ' + this.info.name : 'Convert lead';
    }
    get isConverted() {
        return this.info && this.info.converted;
    }
    get accountOptions() {
        const opts = [{ label: 'Create a new client account "' + ((this.info && this.info.company) || 'the company') + '" (Direct Customer)', value: 'new' }];
        ((this.info && this.info.accounts) || []).forEach((a) => opts.push({ label: 'Use existing: ' + a.name + ' (' + a.sub + ')', value: a.id }));
        return opts;
    }
    handleAccount(event) {
        this.accountChoice = event.detail.value;
    }
    handleCreateOpp(event) {
        this.createOpp = !event.target.checked;
    }
    get skipOpp() {
        return !this.createOpp;
    }
    handleOppName(event) {
        this.oppName = event.target.value;
    }
    get convertDisabled() {
        return this.busy || this.loading || this.isConverted;
    }
    async handleConvert() {
        this.busy = true;
        try {
            const r = await convertLead({
                leadId: this.leadId,
                accountId: this.accountChoice === 'new' ? null : this.accountChoice,
                createOpportunity: this.createOpp,
                opportunityName: this.oppName
            });
            this.toast('Lead converted', r.opportunityId ? 'Account, contact and job "' + r.opportunityName + '" are ready.' : 'Account and contact are ready.', 'success');
            this.dispatchEvent(new CustomEvent('converted', { detail: r }));
        } catch (e) {
            this.toast('Could not convert', errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }
    close() {
        this.dispatchEvent(new CustomEvent('close'));
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
