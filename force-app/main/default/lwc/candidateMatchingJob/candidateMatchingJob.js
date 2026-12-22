import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { encodeDefaultFieldValues } from 'lightning/pageReferenceUtils';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { getPicklistValues } from 'lightning/uiObjectInfoApi';
import OPP_NAME from '@salesforce/schema/Opportunity.Name';
import OPP_STAGE from '@salesforce/schema/Opportunity.StageName';
import OPP_RT from '@salesforce/schema/Opportunity.RecordTypeId';
import OPP_CLOSE from '@salesforce/schema/Opportunity.CloseDate';
import getJobExtras from '@salesforce/apex/CandidateMatchingController.getJobExtras';
import presentCandidates from '@salesforce/apex/CandidateMatchingController.presentCandidates';
import getMatches from '@salesforce/apex/MatchCenterController.getMatches';
import shortlistText from '@salesforce/apex/MatchCenterController.shortlistText';
import rescoreJob from '@salesforce/apex/MatchCenterController.rescoreJob';
import estimateRescoreCalls from '@salesforce/apex/CandidateMatchingController.estimateRescoreCalls';
import LightningConfirm from 'lightning/confirm';

const TABS = [
    { key: 'j360', label: 'Job 360' },
    { key: 'matches', label: 'Matches' },
    { key: 'lineup', label: 'Client lineup' },
    { key: 'interviews', label: 'Interviews & questions' },
    { key: 'offer', label: 'Offer & joining' },
    { key: 'details', label: 'Job details' },
    { key: 'contacts', label: 'Client contacts' },
    { key: 'documents', label: 'Documents' },
    { key: 'activity', label: 'Activity' },
    { key: 'summary', label: 'Summary' }
];
// CM-360: which working view belongs to which stage (the stage path itself still changes the stage)
const STAGE_VIEWS = [
    { tab: 'interviews', stages: ['Internal Eval', 'Solution', 'Demo', 'Solutioning & Architecture Design', 'Effort Estimation & Resource Planning', 'Internal Review'] },
    { tab: 'lineup', stages: ['Cust Eval', 'Client Presentation', 'Quote', 'Costing & Pricing', 'Proposal Development'] },
    { tab: 'offer', stages: ['Negotiate', 'Contract Finalization', 'Awaiting', 'Signature'] },
    { tab: 'summary', stages: ['Closed Won', 'Closed Lost'] }
];
function tabForStage(stage) {
    const v = STAGE_VIEWS.find((x) => x.stages.includes(stage));
    return v ? v.tab : 'j360'; // Discovery, Qualified, Resourcing, Pre-Sales and other early stages: details + JD + matches
}
const JD_FIELDS = ['Job_Tagline__c', 'Seniority__c', 'Experience__c', 'Preferred_Location__c', 'Other_Location__c', 'Status__c',
    'Skills__c', 'Key_Responsibilities__c', 'Required_Qualifications__c'];
const OFFER_FIELDS = ['Status__c', 'Client_Interview_Result__c', 'Joining_Date__c', 'Work_Location__c'];
const PAGE = 50;
const MAX_COMPARE = 4;
const STRONG = 70;
const ELIGIBLE = 50;
const KEY_FIELDS = ['Name', 'AccountId', 'End_Client__c', 'StageName', 'Role_Required__c', 'Experience_Required__c',
    'Skills_Required__c', 'Job_Location__c', 'Resource_Needed__c', 'Priority__c', 'CloseDate', 'OwnerId'];
const MATCH_FILTERS = [
    { key: 'eligible', label: 'Good fit 50+' },
    { key: 'strong', label: 'Strong 70+' },
    { key: 'all', label: 'All' }
];
function ringStyle(v) {
    const p = Math.max(0, Math.min(100, Math.round(v || 0)));
    const c = v >= STRONG ? 'var(--cm-teal-500)' : v >= ELIGIBLE ? 'var(--cm-amber)' : 'var(--cm-line-strong)';
    return 'background: conic-gradient(' + c + ' ' + p + '%, var(--cm-line) 0);';
}
function verdictCls(v) {
    if (v === 'Consistent' || v === 'LinkedIn stronger') return 'cm-pill tone-good';
    if (v === 'Resume overstated') return 'cm-pill tone-wait';
    if (v === 'Mismatch') return 'cm-pill tone-bad';
    return 'cm-pill';
}
const PRESENTED_FIELDS = ['Status__c', 'Client_Interview_Date_Time__c', 'Client_Interview_Result__c', 'Joining_Date__c', 'Remark__c'];

/** CM-TC-018: the Re-score confirmation text with the expected number of Einstein calls. */
function rescoreMessage(calls) {
    if (calls === null || calls === undefined) {
        return 'Re-score may use up to 5 Einstein AI calls (one per top candidate whose details changed). Continue?';
    }
    if (calls === 0) {
        return 'Re-score refreshes the quick-fit scores. About 0 Einstein AI calls are expected: nothing changed for the top candidates. Continue?';
    }
    return 'Re-score will use about ' + calls + ' Einstein AI call' + (calls === 1 ? '' : 's')
        + ' (one per top candidate whose details changed). Continue?';
}
function errorText(e) {
    if (!e) return 'Unknown error';
    if (e.body && e.body.message) return e.body.message;
    return e.message || String(e);
}
function score(r) {
    return r.finalScore !== null && r.finalScore !== undefined ? r.finalScore : r.resumeScore;
}
/** 22-12-2026 (QA SM-L-012): equal scores keep one order: AI-checked first, then higher quick fit, then name. */
function rankCompare(a, b) {
    const d = (score(b) || 0) - (score(a) || 0);
    if (d) return d;
    const ai = (b.aiChecked ? 1 : 0) - (a.aiChecked ? 1 : 0);
    if (ai) return ai;
    const q = (b.quickFit || 0) - (a.quickFit || 0);
    if (q) return q;
    return (a.candidateName || '').localeCompare(b.candidateName || '');
}
/**
 * 22-12-2026 (QA SM-L-001, SM-L-008..010): still available for this job = not yet in its lineup, in the matching
 * pool (not blacklisted / inactive / not available) and not selected or joined on another job.
 */
function isAvailable(r) {
    return (!r.stage || r.stage === 'Matched') && !r.unavailable && !r.takenElsewhere;
}
function splitSkills(s) {
    return (s || '').split(/[,;\n]/).map((x) => x.trim()).filter((x) => x.length > 0);
}
function fmtDateTime(v) {
    if (!v) return 'Not scheduled';
    return new Date(v).toLocaleString('en-IN', { day: '2-digit', month: 'short', hour: '2-digit', minute: '2-digit' });
}
function fmtDate(v) {
    if (!v) return '';
    return new Date(v).toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' });
}

/**
 * Candidate Matching: one job (JD), with everything from its record page. The stage path, matches list, file
 * upload, summary tiles and interview questions are the existing components, embedded unchanged.
 */
export default class CandidateMatchingJob extends NavigationMixin(LightningElement) {
    @api job; // JobRow from CandidateMatchingController.getJobs (header)

    _jobId;
    activeTab = 'matches';
    extras;
    lineup;
    allMatches;
    matchFilter = 'eligible';
    classicView = false;
    showAllFields = false;
    loading = false;
    busy = false;
    remark = '';
    picked = [];
    shortlist;
    editPresentedId;
    isConnected = false;
    @api full = false; // CM-360: the job pane covers the job list
    rankLimit = PAGE;
    viewStage;
    showAllJd = false;

    @wire(getRecord, { recordId: '$_jobId', fields: [OPP_NAME, OPP_STAGE, OPP_RT, OPP_CLOSE] })
    jobRecord;

    get recordTypeId() {
        return this.jobRecord && this.jobRecord.data ? getFieldValue(this.jobRecord.data, OPP_RT) : undefined;
    }
    @wire(getPicklistValues, { recordTypeId: '$recordTypeId', fieldApiName: OPP_STAGE })
    stagePicklist;

    /**
     * 11-12-2026: the stage path keeps full stage names (it scrolls sideways when the screen is narrow or zoomed in);
     * scroll it once per job / stage so the current stage, and Put On Hold after it, are in view.
     */
    renderedCallback() {
        this.scrollPath(0);
    }
    scrollPath(tries) {
        const box = this.template.querySelector('.cm-path');
        const stages = this.stagePicklist && this.stagePicklist.data ? this.stagePicklist.data.values.map((v) => v.value) : [];
        const cur = this.currentStage;
        const key = this._jobId + '|' + cur + '|' + stages.length;
        if (this._pathScrolled === key) return;
        if (!box || !cur || !stages.length || box.scrollWidth <= box.clientWidth) {
            // the stage list and the path draw a moment later: try again (up to ~5 s)
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            if (tries < 10 && !this._pathTimer) this._pathTimer = window.setTimeout(() => {
                this._pathTimer = undefined;
                this.scrollPath(tries + 1);
            }, 500);
            return;
        }
        this._pathScrolled = key;
        const i = Math.max(0, stages.indexOf(cur));
        box.scrollLeft = Math.max(0, ((i + 0.5) / stages.length) * box.scrollWidth - box.clientWidth / 2);
    }
    get currentStage() {
        if (this.jobRecord && this.jobRecord.data) return getFieldValue(this.jobRecord.data, OPP_STAGE);
        return this.job ? this.job.stage : undefined;
    }

    @api
    get jobId() {
        return this._jobId;
    }
    set jobId(v) {
        if (v === this._jobId) return;
        this._jobId = v;
        this.extras = undefined;
        this.lineup = undefined;
        this.allMatches = undefined;
        this.classicView = false;
        this.showAllFields = false;
        this.showAllJd = false;
        this.picked = [];
        this.shortlist = undefined;
        this.rankLimit = PAGE;
        this.viewStage = undefined;
        if (this.isConnected) this.load();
    }

    /** 22-12-2026 (CM-C360-018): "Lineup" from a candidate's 360 ticks that candidate in the lineup. */
    @api
    get preselectCandidate() {
        return this._preselect;
    }
    set preselectCandidate(v) {
        this._preselect = v;
        this.applyPreselect();
    }
    applyPreselect() {
        const id = this._preselect;
        if (!id || !this.lineup) return;
        const r = this.lineup.find((x) => x.candidateId === id);
        if (r && r.stage === 'Matched' && !this.picked.includes(id) && this.picked.length < MAX_COMPARE) {
            this.picked = [...this.picked, id];
        }
        this._preselect = undefined;
    }

    @api
    get tab() {
        return this.activeTab;
    }
    set tab(v) {
        if (v) this.activeTab = v;
    }

    @api
    refresh() {
        return this.load();
    }

    connectedCallback() {
        this.isConnected = true;
        this.load();
    }

    // Fix 5 (14-12-2026): stop the stage-path scroll timer when the job panel closes
    disconnectedCallback() {
        if (this._pathTimer) {
            window.clearTimeout(this._pathTimer);
            this._pathTimer = undefined;
        }
    }

    async load() {
        if (!this._jobId) return;
        const jobId = this._jobId;
        this.loading = true;
        try {
            const [x, m] = await Promise.all([
                getJobExtras({ jobId }),
                getMatches({ contextId: jobId, jobId, filter: 'all' })
            ]);
            if (jobId !== this._jobId) return;
            this.extras = x;
            this.allMatches = (m || []).slice().sort(rankCompare);
            // the lineup keeps its earlier rule: final score 50 or more
            this.lineup = this.allMatches.filter((r) => r.finalScore !== null && r.finalScore !== undefined && r.finalScore >= ELIGIBLE);
            this.applyPreselect();
            // Fix 9 (09-12-2026): nothing is pre-ticked; the recruiter picks who is presented (presenting emails the candidate)
        } catch (e) {
            this.toast('Could not load the job', errorText(e), 'error');
        } finally {
            this.loading = false;
        }
    }

    // ------------------------------------------------------------------ header

    get keyed() {
        // re-creates the embedded components when another job is opened
        return this._jobId ? [{ key: this._jobId }] : [];
    }
    get title() {
        if (this.job && this.job.name) return this.job.name;
        if (this.jobRecord && this.jobRecord.data) return getFieldValue(this.jobRecord.data, OPP_NAME);
        return 'Job';
    }
    get subtitle() {
        if (!this.job || this.job.need === undefined) return this.currentStage || '';
        const bits = [this.job.client, 'owner ' + (this.job.owner || '—'), this.job.need + ' position' + (this.job.need === 1 ? '' : 's')];
        if (this.job.priority) bits.push('priority ' + this.job.priority);
        return bits.filter(Boolean).join(' · ');
    }
    get onHold() {
        return this.job && this.job.onHold;
    }

    /** CM-360: "Job 360" opens the in-tab full view; the standard page is the small "Open in Salesforce" link. */
    openJob360() {
        this.activeTab = 'j360';
        if (!this.full) this.dispatchEvent(new CustomEvent('fullview', { detail: { full: true } }));
        this.scrollToTabs();
    }
    toggleFull() {
        this.dispatchEvent(new CustomEvent('fullview', { detail: { full: !this.full } }));
    }
    get fullLabel() {
        return this.full ? 'Show job list' : 'Full view';
    }
    get fullIcon() {
        return this.full ? 'utility:contract_alt' : 'utility:expand_alt';
    }
    openRecord() {
        this.navTo(this._jobId);
    }
    scrollToTabs() {
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            const el = this.template.querySelector('.cm-tabs');
            if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        }, 0);
    }

    // ------------------------------------------------------------------ CM-360: stage-wise working view

    get stageChips() {
        const pl = this.stagePicklist && this.stagePicklist.data ? this.stagePicklist.data.values.map((v) => v.value) : [];
        const current = this.currentStage;
        const values = pl.length ? pl : current ? [current] : [];
        const shown = this.viewStage || current;
        return values.map((s) => ({
            key: s,
            label: s,
            cls: 'cm-stagechip' + (s === current ? ' is-current' : '') + (s === shown && tabForStage(s) === this.activeTab ? ' is-on' : ''),
            title: (s === current ? 'Current stage · ' : '') + 'Show the work for ' + s
        }));
    }
    get hasStageChips() {
        return this.stageChips.length > 0;
    }
    handleStageView(event) {
        const stage = event.currentTarget.dataset.stage;
        this.viewStage = stage;
        this.activeTab = tabForStage(stage);
        this.classicView = false;
    }
    async handleRescore() {
        this.busy = true;
        try {
            // CM-TC-018: say how many Einstein calls this will use before it runs
            let calls = null;
            try {
                calls = await estimateRescoreCalls({ jobId: this._jobId });
            } catch (e) {
                calls = null;
            }
            const ok = await LightningConfirm.open({
                label: 'Re-score this job?',
                theme: 'warning',
                message: rescoreMessage(calls)
            });
            if (!ok) return;
            await rescoreJob({ jobId: this._jobId });
            // CM-MSG-5: say how many AI calls it uses
            const used = calls === null || calls === undefined ? '' : ' It uses about ' + calls + (calls === 1 ? ' AI call.' : ' AI calls.');
            this.toast('Re-scoring started', 'The candidates of this job are being scored again.' + used + ' Refresh in a minute to see the new scores.', 'success');
        } catch (e) {
            this.toast('Could not re-score', errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }
    handleRefresh() {
        this.load();
        if (this._jobId) notifyRecordUpdateAvailable([{ recordId: this._jobId }]).catch(() => {});
        this.dispatchEvent(new CustomEvent('changed'));
    }

    // ------------------------------------------------------------------ tabs

    get tabs() {
        const closed = /^Closed/.test(this.currentStage || '');
        return TABS.filter((t) => t.key !== 'summary' || closed || this.activeTab === 'summary').map((t) => {
            let label = t.label;
            if (t.key === 'lineup' && this.extras) label += ' (' + this.extras.presented.length + ')';
            if (t.key === 'interviews' && this.extras) label = 'Interviews (' + this.extras.interviews.length + ') & questions';
            return { ...t, label, cls: 'cm-tab' + (t.key === this.activeTab ? ' is-on' : ''), selected: t.key === this.activeTab ? 'true' : 'false' };
        });
    }
    handleTab(event) {
        this.activeTab = event.currentTarget.dataset.key;
    }
    get isDetails() {
        return this.activeTab === 'details';
    }
    get isMatches() {
        return this.activeTab === 'matches';
    }
    get isLineup() {
        return this.activeTab === 'lineup';
    }
    get isInterviews() {
        return this.activeTab === 'interviews';
    }
    get isContacts() {
        return this.activeTab === 'contacts';
    }
    get isDocuments() {
        return this.activeTab === 'documents';
    }
    get isActivity() {
        return this.activeTab === 'activity';
    }
    get isJ360() {
        return this.activeTab === 'j360';
    }
    get isOffer() {
        return this.activeTab === 'offer';
    }
    get isSummary() {
        return this.activeTab === 'summary';
    }

    // ------------------------------------------------------------------ CM-360: Job 360 cards

    get jdId() {
        return this.extras ? this.extras.jdId : undefined;
    }
    get jdTitle() {
        return this.extras && this.extras.jdName ? 'Job description · ' + this.extras.jdName : 'Job description';
    }
    get jdFields() {
        return JD_FIELDS;
    }
    get jdFallbackFields() {
        return ['Job_Description__c'];
    }
    toggleAllJd() {
        this.showAllJd = !this.showAllJd;
    }
    get allJdLabel() {
        return this.showAllJd ? 'Key JD fields' : 'All JD fields';
    }
    openJd() {
        this.navTo(this.jdId);
    }
    jobSaved() {
        this.toast('Saved', 'Job details updated.', 'success');
        this.dispatchEvent(new CustomEvent('changed'));
    }
    jobSaveError(event) {
        const d = event.detail || {};
        this.toast('Could not save', d.detail || d.message || 'Check the highlighted fields.', 'error');
    }
    get topRanked() {
        return this.ranked.slice(0, 5);
    }
    get topContacts() {
        return this.contactRows.slice(0, 5);
    }
    get topPresented() {
        return this.presentedRows.slice(0, 5);
    }
    get topInterviews() {
        return this.interviewRows.slice(0, 5);
    }
    get topActivity() {
        return this.activityRows.slice(0, 5);
    }
    goTab(event) {
        this.activeTab = event.currentTarget.dataset.tab;
        this.scrollToTabs();
    }

    // ------------------------------------------------------------------ CM-360: offer & joining, summary

    get offerFieldItems() {
        return OFFER_FIELDS.map((f) => ({ key: f, name: f }));
    }
    get keyFieldItems() {
        return KEY_FIELDS.map((f) => ({ key: f, name: f }));
    }
    get offerRows() {
        return this.presentedRows.filter((p) => !['Rejected', 'Withdrawn', 'Screening Rejected'].includes(p.status));
    }
    get hasOfferRows() {
        return this.offerRows.length > 0;
    }
    get summaryStats() {
        const p = this.extras ? this.extras.presented : [];
        const count = (list) => p.filter((x) => list.includes(x.status)).length;
        const close = this.jobRecord && this.jobRecord.data ? getFieldValue(this.jobRecord.data, OPP_CLOSE) : null;
        return [
            { key: 'st', label: 'Stage', value: this.currentStage || '—' },
            { key: 'cl', label: 'Close date', value: close ? fmtDate(close) : '—' },
            { key: 'po', label: 'Positions', value: this.job && this.job.need !== undefined ? this.job.need : '—' },
            { key: 'be', label: 'Best score', value: this.bestText },
            { key: 'pr', label: 'Presented', value: p.length },
            { key: 'se', label: 'Selected', value: count(['Selected']) },
            { key: 'jo', label: 'Joined', value: count(['Joined']) },
            { key: 're', label: 'Rejected / withdrawn', value: count(['Rejected', 'Withdrawn', 'Screening Rejected']) },
            { key: 'iv', label: 'Interviews', value: this.extras ? this.extras.interviews.length : '—' }
        ];
    }

    // ------------------------------------------------------------------ score header

    get bestMatch() {
        return (this.allMatches || []).find(isAvailable);
    }
    get bestValue() {
        const b = this.bestMatch;
        if (b) return score(b);
        if (this.allMatches && this.allMatches.length) return null;
        return this.job ? this.job.best : null;
    }
    get bestText() {
        const v = this.bestValue;
        return v === null || v === undefined ? '—' : String(Math.round(v));
    }
    get bestRing() {
        return ringStyle(this.bestValue);
    }
    get bestWho() {
        const b = this.bestMatch;
        if (!b && this.allMatches && this.allMatches.length) return 'No one available';
        return b ? b.candidateName : 'No match yet';
    }
    get bestTitle() {
        const b = this.bestMatch;
        return b ? b.candidateName + ' - open Candidate 360' : '';
    }
    get bestMeta() {
        const b = this.bestMatch;
        return b ? [b.designation, b.experience].filter(Boolean).join(' · ') : '';
    }
    get scoreStats() {
        // 22-12-2026 (QA SM-L-001): the headline counts only people still available for this job
        const all = (this.allMatches || []).filter(isAvailable);
        const eligible = all.filter((r) => score(r) >= ELIGIBLE).length;
        const strong = all.filter((r) => score(r) >= STRONG).length;
        const checked = all.filter((r) => score(r) >= ELIGIBLE && r.linkedInScore !== null && r.linkedInScore !== undefined).length;
        const x = this.extras;
        return [
            { key: 's', label: 'Strong 70+ available', value: strong, tab: 'matches', filter: 'strong' },
            { key: 'e', label: 'Good fit 50+ available', value: eligible, tab: 'matches', filter: 'eligible' },
            { key: 'l', label: 'LinkedIn checked', value: checked + ' / ' + eligible, tab: 'matches', filter: 'eligible' },
            { key: 'p', label: 'Presented', value: x ? x.presented.length : '—', tab: 'lineup' },
            { key: 'i', label: 'Interviews', value: x ? x.interviews.length : '—', tab: 'interviews' }
        ];
    }
    handleScoreStat(event) {
        const d = event.currentTarget.dataset;
        this.activeTab = d.tab;
        if (d.filter) {
            this.matchFilter = d.filter;
            this.classicView = false;
        }
        // bring the chosen section into view (it sits below the header and stage path)
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            const el = this.template.querySelector('.cm-tabs');
            if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        }, 0);
    }

    // ------------------------------------------------------------------ ranked matches

    get matchFilters() {
        const all = this.allMatches || [];
        const n = { eligible: all.filter((r) => score(r) >= ELIGIBLE).length, strong: all.filter((r) => score(r) >= STRONG).length, all: all.length };
        return MATCH_FILTERS.map((f) => ({ ...f, label: f.label + ' · ' + n[f.key], cls: f.key === this.matchFilter ? 'is-on' : '' }));
    }
    handleMatchFilter(event) {
        this.matchFilter = event.currentTarget.dataset.key;
        this.rankLimit = PAGE;
    }
    toggleClassic() {
        this.classicView = !this.classicView;
    }
    get ranked() {
        const min = this.matchFilter === 'strong' ? STRONG : this.matchFilter === 'eligible' ? ELIGIBLE : -1;
        return (this.allMatches || [])
            .filter((r) => min < 0 || score(r) >= min)
            .slice(0, this.rankLimit)
            .map((r, i) => {
                const s = score(r);
                const fmt = (v) => (v === null || v === undefined ? '—' : String(Math.round(v)));
                const matched = splitSkills(r.matched).slice(0, 6).map((t, j) => ({ key: r.candidateId + 'm' + j, text: '✔ ' + t, cls: 'cm-tag is-yes' }));
                const missing = splitSkills(r.missing).slice(0, 4).map((t, j) => ({ key: r.candidateId + 'x' + j, text: '✖ ' + t, cls: 'cm-tag is-no' }));
                const tags = matched.concat(missing);
                const why = r.reasons || r.explanation || '';
                return {
                    key: r.id || r.candidateId,
                    rank: i + 1,
                    candidateId: r.candidateId,
                    candidateName: r.candidateName,
                    ring: ringStyle(s),
                    finalText: fmt(s),
                    resumeText: fmt(r.resumeScore),
                    liText: fmt(r.linkedInScore),
                    resumeBar: 'width:' + Math.round(r.resumeScore || 0) + '%',
                    liBar: 'width:' + Math.round(r.linkedInScore || 0) + '%',
                    meta: [r.designation, r.experience, r.location].filter(Boolean).join(' · '),
                    verdictCls: verdictCls(r.verdict),
                    verdictText: r.verdict || 'LinkedIn not checked',
                    presented: r.stage && r.stage !== 'Matched',
                    stage: r.stage,
                    stageCls: ['Rejected', 'Withdrawn', 'Screening Rejected', 'Screened - Not Selected', 'Not Interested'].includes(r.stage)
                        ? 'cm-pill tone-bad' : 'cm-pill tone-good',
                    // 22-12-2026 (QA SM-L-003..011): where the person stands; taken or booked people are not offered again
                    unavailable: r.unavailable,
                    interviewHere: r.interviewHere,
                    duplicateOf: r.duplicateOf,
                    notes: (r.notes || []).map((t, j) => ({ key: r.candidateId + 'n' + j, text: t,
                        cls: /^(Joined|Selected)/.test(t) ? 'cm-pill tone-bad' : 'cm-pill tone-info' })),
                    canPick: isAvailable(r) && !r.interviewHere && r.finalScore >= ELIGIBLE,
                    canBook: !r.unavailable && !r.interviewHere && !r.takenElsewhere,
                    tags,
                    hasTags: tags.length > 0,
                    why: why.length > 260 ? why.slice(0, 259) + '…' : why
                };
            });
    }
    get hasRanked() {
        return this.ranked.length > 0;
    }
    /** CM-360: long lists render 50 at a time. */
    get rankedMore() {
        const min = this.matchFilter === 'strong' ? STRONG : this.matchFilter === 'eligible' ? ELIGIBLE : -1;
        const total = (this.allMatches || []).filter((r) => min < 0 || score(r) >= min).length;
        return total > this.rankLimit ? 'Show more (' + (total - this.rankLimit) + ' left)' : '';
    }
    showMoreRanked() {
        this.rankLimit += PAGE;
    }
    get rankedEmpty() {
        if (!this.allMatches) return 'Loading the matches…';
        if (!this.allMatches.length) return 'Nobody has been scored for this job yet. Use Re-score above.';
        return 'Nobody in this score range. Try “All”.';
    }
    addToLineup(event) {
        const id = event.currentTarget.dataset.id;
        if (!this.picked.includes(id)) {
            if (this.picked.length >= MAX_COMPARE) {
                this.toast('Lineup is full', 'Compare up to ' + MAX_COMPARE + ' people at a time. Untick someone first.', 'warning');
            } else {
                this.picked = [...this.picked, id];
            }
        }
        this.activeTab = 'lineup';
    }
    bookInterviewFor(event) {
        this.newRecord('Interview__c', { Opportunity__c: this._jobId, Candidate_Name__c: event.currentTarget.dataset.id });
    }
    openCandidate(event) {
        event.preventDefault();
        event.stopPropagation();
        const id = event.currentTarget.dataset.id;
        if (id) this.dispatchEvent(new CustomEvent('opencandidate', { detail: { candidateId: id } }));
    }

    // ------------------------------------------------------------------ details

    get keyFields() {
        return KEY_FIELDS;
    }
    toggleAllFields() {
        this.showAllFields = !this.showAllFields;
    }
    get allFieldsLabel() {
        return this.showAllFields ? 'Key fields only' : 'Show all fields';
    }

    get holdLog() {
        return this.extras ? this.extras.holdLog.map((t, i) => ({ key: i, text: t })) : [];
    }
    get hasHoldLog() {
        return this.holdLog.length > 0;
    }

    // ------------------------------------------------------------------ lineup

    get people() {
        return (this.lineup || []).map((r) => {
            const s = score(r);
            const on = this.picked.includes(r.candidateId);
            return {
                key: r.candidateId,
                id: r.candidateId,
                name: r.candidateName,
                meta: [r.designation, r.experience].filter(Boolean).join(' · '),
                score: s === null || s === undefined ? '—' : Math.round(s),
                verdict: r.verdict || 'LinkedIn not checked',
                presented: r.stage !== 'Matched',
                stage: r.stage,
                checked: on,
                disabled: r.stage !== 'Matched' || (!on && this.picked.length >= MAX_COMPARE),
                cls: 'cm-person' + (on ? ' is-on' : '')
            };
        });
    }
    get hasPeople() {
        return this.people.length > 0;
    }
    handlePick(event) {
        const id = event.target.dataset.id;
        const on = event.target.checked;
        this.picked = on ? [...this.picked, id] : this.picked.filter((x) => x !== id);
    }
    get chosen() {
        const byId = new Map((this.lineup || []).map((r) => [r.candidateId, r]));
        return this.picked.map((id) => byId.get(id)).filter(Boolean);
    }
    get hasChosen() {
        return this.chosen.length > 0;
    }
    get compareHead() {
        return this.chosen.map((r) => ({ key: r.candidateId, name: r.candidateName, meta: r.designation || '' }));
    }
    get compareRows() {
        const chosen = this.chosen;
        if (!chosen.length) return [];
        const rows = [];
        const add = (key, label, fn, kind) => {
            rows.push({
                key,
                label,
                kind: 'cm-row ' + (kind || ''),
                cells: chosen.map((r) => {
                    const c = fn(r);
                    return { key: key + r.candidateId, text: c.text, cls: 'cm-cell ' + (c.cls || '') };
                })
            });
        };
        const num = (v) => (v === null || v === undefined ? '—' : String(Math.round(v)));
        add('final', 'Final score', (r) => ({ text: num(score(r)), cls: 'is-strong' }), 'is-key');
        add('resume', 'Resume score', (r) => ({ text: num(r.resumeScore) }));
        add('li', 'LinkedIn score', (r) => ({ text: num(r.linkedInScore) }));
        add('verdict', 'LinkedIn check', (r) => ({
            text: r.verdict || 'Not checked',
            cls: r.verdict === 'Mismatch' || r.verdict === 'Resume overstated' ? 'is-warn' : r.verdict ? 'is-yes' : 'is-muted'
        }));
        add('exp', 'Experience', (r) => ({ text: r.experience || '—' }));
        add('loc', 'Location', (r) => ({ text: r.location || '—' }));
        // requirement rows: the JD skills, read from what the matcher found and missed
        const skills = [];
        const seen = new Set();
        (this.lineup || []).forEach((r) => {
            splitSkills(r.matched).concat(splitSkills(r.missing)).forEach((s) => {
                const k = s.toLowerCase();
                if (!seen.has(k) && skills.length < 14) {
                    seen.add(k);
                    skills.push(s);
                }
            });
        });
        skills.forEach((s, i) => {
            const k = s.toLowerCase();
            add('sk' + i, s, (r) => {
                if (splitSkills(r.matched).some((x) => x.toLowerCase() === k)) return { text: '✔ has it', cls: 'is-yes' };
                if (splitSkills(r.missing).some((x) => x.toLowerCase() === k)) return { text: '✖ missing', cls: 'is-no' };
                return { text: '—', cls: 'is-muted' };
            }, 'is-skill');
        });
        add('why', 'Why (LinkedIn check)', (r) => ({ text: r.reasons || r.explanation || '—', cls: 'is-note' }));
        return rows;
    }
    get warnText() {
        const w = this.chosen.filter((r) => r.verdict === 'Mismatch' || r.verdict === 'Resume overstated');
        if (!w.length) return '';
        return w.map((r) => r.candidateName + ': ' + r.verdict.toLowerCase()).join(' · ') + '. Clear this on a call before you present.';
    }
    get presentLabel() {
        const n = this.chosen.length;
        return n ? 'Present ' + n + ' to client' : 'Present to client';
    }
    get presentDisabled() {
        return this.busy || !this.chosen.length;
    }
    handleRemark(event) {
        this.remark = event.target.value;
    }
    async handlePresent() {
        this.busy = true;
        try {
            const n = await presentCandidates({ jobId: this._jobId, candidateIds: this.picked, remark: this.remark });
            this.toast(n + ' presented', n ? 'A Presented Candidate record was created for each person.' : 'They were already presented for this job.', 'success');
            this.picked = [];
            this.remark = '';
            await this.load();
            this.dispatchEvent(new CustomEvent('changed'));
        } catch (e) {
            this.toast('Could not present', errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }
    async handleCopy() {
        this.busy = true;
        try {
            const text = await shortlistText({ jobId: this._jobId, markSent: false });
            try {
                await navigator.clipboard.writeText(text);
                this.toast('Shortlist copied', 'Paste it into your email to the client.', 'success');
            } catch (e) {
                this.shortlist = text;
            }
        } catch (e) {
            this.toast('Could not build the shortlist', errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }
    closeShortlist() {
        this.shortlist = undefined;
    }

    get presentedRows() {
        return this.extras
            ? this.extras.presented.map((p) => ({
                  ...p,
                  when: fmtDate(p.onDate),
                  interviewOn: p.whenOn ? fmtDateTime(p.whenOn) : '',
                  pill: 'cm-pill ' + this.statusTone(p.status)
              }))
            : [];
    }
    get hasPresented() {
        return this.presentedRows.length > 0;
    }
    statusTone(s) {
        if (s === 'Presented') return 'tone-wait';
        if (s === 'Selected' || s === 'Joined' || s === 'Client Interview Scheduled' || s === 'Client Interview Completed') return 'tone-good';
        if (s === 'Rejected' || s === 'Withdrawn' || s === 'Screening Rejected') return 'tone-bad';
        return '';
    }
    get presentedFields() {
        return PRESENTED_FIELDS;
    }
    openPresented(event) {
        this.editPresentedId = event.currentTarget.dataset.id;
    }
    closePresented() {
        this.editPresentedId = undefined;
    }
    async presentedSaved() {
        this.editPresentedId = undefined;
        this.toast('Saved', 'Client decision updated.', 'success');
        await this.load();
        this.dispatchEvent(new CustomEvent('changed'));
    }

    // ------------------------------------------------------------------ interviews, contacts, activity

    get interviewRows() {
        return this.extras ? this.extras.interviews.map((i) => ({ ...i, when: fmtDateTime(i.whenOn) })) : [];
    }
    get hasInterviews() {
        return this.interviewRows.length > 0;
    }
    get contactRows() {
        return this.extras ? this.extras.contacts : [];
    }
    get hasContacts() {
        return this.contactRows.length > 0;
    }
    get activityRows() {
        return this.extras ? this.extras.activities.map((a) => ({ ...a, when: fmtDate(a.onDate) })) : [];
    }
    get hasActivity() {
        return this.activityRows.length > 0;
    }

    newInterview() {
        this.newRecord('Interview__c', { Opportunity__c: this._jobId });
    }
    manageContacts() {
        this[NavigationMixin.Navigate]({
            type: 'standard__recordRelationshipPage',
            attributes: { recordId: this._jobId, objectApiName: 'Opportunity', relationshipApiName: 'OpportunityContactRoles', actionName: 'view' }
        });
    }
    logCall() {
        this.newRecord('Task', { WhatId: this._jobId, Subject: 'Call', TaskSubtype: 'Call', Status: 'Completed' });
    }
    newTask() {
        this.newRecord('Task', { WhatId: this._jobId });
    }
    newEvent() {
        this.newRecord('Event', { WhatId: this._jobId });
    }
    openRow(event) {
        this.navTo(event.currentTarget.dataset.id);
    }

    // ------------------------------------------------------------------ helpers

    newRecord(objectApiName, defaults) {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName, actionName: 'new' },
            state: { defaultFieldValues: encodeDefaultFieldValues(defaults), navigationLocation: 'RELATED_LIST' }
        });
    }
    navTo(recordId) {
        if (!recordId) return;
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId, actionName: 'view' } });
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}