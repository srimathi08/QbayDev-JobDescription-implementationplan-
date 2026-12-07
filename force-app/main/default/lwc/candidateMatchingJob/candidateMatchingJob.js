import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { encodeDefaultFieldValues } from 'lightning/pageReferenceUtils';
import getJobExtras from '@salesforce/apex/CandidateMatchingController.getJobExtras';
import presentCandidates from '@salesforce/apex/CandidateMatchingController.presentCandidates';
import getMatches from '@salesforce/apex/MatchCenterController.getMatches';
import shortlistText from '@salesforce/apex/MatchCenterController.shortlistText';
import rescoreJob from '@salesforce/apex/MatchCenterController.rescoreJob';

const TABS = [
    { key: 'matches', label: 'Matches' },
    { key: 'lineup', label: 'Client lineup' },
    { key: 'interviews', label: 'Interviews & questions' },
    { key: 'details', label: 'Job details' },
    { key: 'contacts', label: 'Client contacts' },
    { key: 'documents', label: 'Documents' },
    { key: 'activity', label: 'Activity' }
];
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

function errorText(e) {
    if (!e) return 'Unknown error';
    if (e.body && e.body.message) return e.body.message;
    return e.message || String(e);
}
function score(r) {
    return r.finalScore !== null && r.finalScore !== undefined ? r.finalScore : r.resumeScore;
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
        this.picked = [];
        this.shortlist = undefined;
        if (this.isConnected) this.load();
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
            this.allMatches = (m || []).slice().sort((a, b) => (score(b) || 0) - (score(a) || 0));
            // the lineup keeps its earlier rule: final score 50 or more
            this.lineup = this.allMatches.filter((r) => r.finalScore !== null && r.finalScore !== undefined && r.finalScore >= ELIGIBLE);
            if (!this.picked.length) {
                this.picked = this.lineup
                    .filter((r) => score(r) >= STRONG && r.stage === 'Matched')
                    .slice(0, 3)
                    .map((r) => r.candidateId);
            }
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
        return this.job ? this.job.name : 'Job';
    }
    get subtitle() {
        if (!this.job) return '';
        const bits = [this.job.client, 'owner ' + (this.job.owner || '—'), this.job.need + ' position' + (this.job.need === 1 ? '' : 's')];
        if (this.job.priority) bits.push('priority ' + this.job.priority);
        return bits.filter(Boolean).join(' · ');
    }
    get onHold() {
        return this.job && this.job.onHold;
    }

    openRecord() {
        this.navTo(this._jobId);
    }
    async handleRescore() {
        this.busy = true;
        try {
            await rescoreJob({ jobId: this._jobId });
            this.toast('Re-scoring started', 'Refresh in a minute to see the new scores.', 'success');
        } catch (e) {
            this.toast('Could not re-score', errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }
    handleRefresh() {
        this.load();
        this.dispatchEvent(new CustomEvent('changed'));
    }

    // ------------------------------------------------------------------ tabs

    get tabs() {
        return TABS.map((t) => {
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

    // ------------------------------------------------------------------ score header

    get bestMatch() {
        return (this.allMatches || [])[0];
    }
    get bestValue() {
        const b = this.bestMatch;
        if (b) return score(b);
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
        const all = this.allMatches || [];
        const eligible = all.filter((r) => score(r) >= ELIGIBLE).length;
        const strong = all.filter((r) => score(r) >= STRONG).length;
        const checked = all.filter((r) => score(r) >= ELIGIBLE && r.linkedInScore !== null && r.linkedInScore !== undefined).length;
        const x = this.extras;
        return [
            { key: 's', label: 'Strong 70+', value: strong, tab: 'matches', filter: 'strong' },
            { key: 'e', label: 'Good fit 50+', value: eligible, tab: 'matches', filter: 'eligible' },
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
    }
    toggleClassic() {
        this.classicView = !this.classicView;
    }
    get ranked() {
        const min = this.matchFilter === 'strong' ? STRONG : this.matchFilter === 'eligible' ? ELIGIBLE : -1;
        return (this.allMatches || [])
            .filter((r) => min < 0 || score(r) >= min)
            .slice(0, 60)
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
                    canPick: (!r.stage || r.stage === 'Matched') && r.finalScore >= ELIGIBLE,
                    tags,
                    hasTags: tags.length > 0,
                    why: why.length > 260 ? why.slice(0, 259) + '…' : why
                };
            });
    }
    get hasRanked() {
        return this.ranked.length > 0;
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