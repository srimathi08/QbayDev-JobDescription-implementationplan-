import { LightningElement, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { EnclosingUtilityId, minimize } from 'lightning/platformUtilityBarApi';

/**
 * 10-12-2026 B1: "Candidate Matching" in the Q Sales utility bar. Leads, Accounts and Opportunities open the
 * standard Salesforce lists, which have no way back; from any page of the app this item returns to the exact
 * place last open in Candidate Matching (view, job, candidate - saved by candidateMatching.rememberPlace)
 * or to one of its main views. Reads browser storage only; no Apex, no data.
 */
const LAST_PLACE_KEY = 'cm:lastPlace';
const TAB = 'Candidate_Matching';
const VIEWS = [
    { key: 'overview', label: 'Overview', icon: 'utility:home' },
    { key: 'jobs', label: 'Jobs', icon: 'utility:case' },
    { key: 'lineups', label: 'Client lineups', icon: 'utility:groups' },
    { key: 'interviews', label: 'Interview schedule', icon: 'utility:event' },
    { key: 'linkedin', label: 'LinkedIn check', icon: 'utility:check' },
    { key: 'pool', label: 'Talent pool', icon: 'utility:people' }
];

export function readLastPlace() {
    for (const store of ['sessionStorage', 'localStorage']) {
        try {
            const raw = window[store].getItem(LAST_PLACE_KEY);
            if (raw) {
                const p = JSON.parse(raw);
                if (p && p.state && p.state.c__view) return p;
            }
        } catch (e) {
            // storage blocked or damaged: try the next one
        }
    }
    return null;
}

export default class CmUtilityHome extends NavigationMixin(LightningElement) {
    views = VIEWS;
    last = null;

    @wire(EnclosingUtilityId) utilityId;

    connectedCallback() {
        this.refresh();
    }

    /** the panel stays alive between openings, so the saved place is read again when the pointer enters it */
    refresh() {
        this.last = readLastPlace();
    }

    get hasLast() {
        return !!this.last;
    }
    get lastLabel() {
        return this.last ? this.last.label : '';
    }

    backToLast() {
        this.refresh();
        this.open(this.last ? this.last.state : { c__view: 'overview' });
    }

    openView(event) {
        this.open({ c__view: event.currentTarget.dataset.key });
    }

    open(state) {
        this[NavigationMixin.Navigate]({ type: 'standard__navItemPage', attributes: { apiName: TAB }, state });
        if (this.utilityId) {
            minimize(this.utilityId).catch(() => {
                // the panel just stays open
            });
        }
    }
}