// Match Center (03-12-2026): one component for the Match Center tab, job pages, candidate pages (Candidate 360)
// and client account pages (Client 360). Every area is a tile; one panel opens under the tiles at a time.
// Scores are only read here; scoring stays in JobMatchJob / LinkedInScoreJob / the LinkedIn extension.
import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { encodeDefaultFieldValues } from 'lightning/pageReferenceUtils';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import USER_ID from '@salesforce/user/Id';
import getView from '@salesforce/apex/MatchCenterController.getView';
import getMatches from '@salesforce/apex/MatchCenterController.getMatches';
import getJobs from '@salesforce/apex/MatchCenterController.getJobs';
import getChecklist from '@salesforce/apex/MatchCenterController.getChecklist';
import setStep from '@salesforce/apex/MatchCenterController.setStep';
import getFeed from '@salesforce/apex/MatchCenterController.getFeed';
import postToFeed from '@salesforce/apex/MatchCenterController.postToFeed';
import getItems from '@salesforce/apex/MatchCenterController.getItems';
import getAutomation from '@salesforce/apex/MatchCenterController.getAutomation';
import markReviewed from '@salesforce/apex/MatchCenterController.markReviewed';
import logCall from '@salesforce/apex/MatchCenterController.logCall';
import rescoreJob from '@salesforce/apex/MatchCenterController.rescoreJob';
import shortlistText from '@salesforce/apex/MatchCenterController.shortlistText';

const VERDICT_PILL = {
    Consistent: 'qb-pill qb-pill-success',
    'LinkedIn stronger': 'qb-pill qb-pill-success',
    'Resume overstated': 'qb-pill qb-pill-warning',
    Mismatch: 'qb-pill qb-pill-error',
    Unverified: 'qb-pill qb-pill-info'
};
const STAGE_PILL = {
    Joined: 'qb-pill qb-pill-success',
    Selected: 'qb-pill qb-pill-success',
    Presented: 'qb-pill qb-pill-review',
    'Client Interview Scheduled': 'qb-pill qb-pill-review',
    'Client Interview Completed': 'qb-pill qb-pill-review',
    Rejected: 'qb-pill qb-pill-error',
    Withdrawn: 'qb-pill qb-pill-error'
};
// which tiles show the match list, and with which filter first
const MATCH_TILES = { best: 'all', strong: 'strong', review: 'review' };
const ITEM_TILES = new Set(['interviews', 'pipeline', 'presented', 'selected', 'documents', 'activity']);
const FILTERS = [
    { value: 'all', label: 'All' },
    { value: 'shortlist', label: '50+' },
    { value: 'strong', label: '70+' },
    { value: 'unverified', label: 'Unverified' },
    { value: 'conflicts', label: 'Conflicts' }
];

function scoreClass(score) {
    if (score === null || score === undefined) return 'ring ring-low';
    if (score >= 70) return 'ring ring-good';
    if (score >= 50) return 'ring ring-ok';
    return 'ring ring-low';
}
function fmtDate(value, withTime) {
    if (!value) return '';
    const d = new Date(value);
    const opts = withTime ? { day: '2-digit', month: 'short', hour: '2-digit', minute: '2-digit' } : { day: '2-digit', month: 'short', year: 'numeric' };
    return d.toLocaleString('en-IN', opts);
}
function splitList(text) {
    return (text || '').split(/[,;\n]/).map((s) => s.trim()).filter((s) => s).slice(0, 20);
}
function errorText(e) {
    return (e && e.body && e.body.message) || (e && e.message) || 'Something went wrong.';
}

export default class QbayMatchCenter extends NavigationMixin(LightningElement) {
    @api recordId;
    @api objectApiName;

    contextId;
    jobId;
    stack = [];
    view;
    activeTile;
    loading = true;
    panelLoading = false;
    error;
    panelError;

    // panel data
    matchFilter = 'all';
    matches = [];
    openMatchId;
    jobs = [];
    steps = [];
    posts = [];
    items = [];
    automation;
    postText = '';
    mentionUserId;
    callFor; // step key while the Log call form is open
    callSubject = 'Screening call';
    callNotes = '';
    shortlist;
    busy = false;

    connectedCallback() {
        this.contextId = this.recordId || null;
        this.load();
    }

    // ------------------------------------------------------------------ loading

    async load(keepTile) {
        this.loading = true;
        this.error = undefined;
        try {
            const v = await getView({ contextId: this.contextId, jobId: this.jobId || null });
            this.view = v;
            this.jobId = v.jobId || null;
            const remembered = this.remembered();
            const keys = v.tiles.map((t) => t.key);
            let tile = keepTile && keys.includes(this.activeTile) ? this.activeTile : null;
            if (!tile && remembered && keys.includes(remembered)) tile = remembered;
            this.activeTile = tile || v.defaultTile || keys[0];
            await this.loadPanel();
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.loading = false;
        }
    }

    async loadPanel() {
        const key = this.activeTile;
        if (!key) return;
        this.panelLoading = true;
        this.panelError = undefined;
        this.shortlist = undefined;
        this.callFor = undefined;
        try {
            if (this.isMatchPanel) {
                this.matches = await getMatches({ contextId: this.contextId, jobId: this.jobId, filter: this.matchFilter });
            } else if (this.isJobsPanel) {
                this.jobs = await getJobs({ clientId: this.mode === 'client' ? this.contextId : null });
            } else if (key === 'checklist') {
                const jobId = this.checklistJobId;
                if (this.isCandidate) {
                    this.steps = jobId ? await getChecklist({ candidateId: this.contextId, jobId }) : [];
                } else if (this.isClient) {
                    this.steps = jobId ? await getChecklist({ candidateId: null, jobId }) : [];
                } else {
                    // job page: that job; tab: the chosen job, or the due list across all jobs
                    this.steps = await getChecklist({ candidateId: null, jobId: jobId || null });
                }
            } else if (key === 'chatter') {
                this.posts = await getFeed({ contextId: this.contextId, jobId: this.jobId });
            } else if (ITEM_TILES.has(key)) {
                this.items = await getItems({ contextId: this.contextId, jobId: this.jobId, kind: key });
            } else if (key === 'auto') {
                this.automation = await getAutomation();
            }
        } catch (e) {
            this.panelError = errorText(e);
        } finally {
            this.panelLoading = false;
        }
    }

    remembered() {
        try {
            return window.localStorage.getItem('qbayMatchCenter:' + (this.view ? this.view.mode : '') + ':' + USER_ID);
        } catch (e) {
            return null;
        }
    }

    remember(key) {
        try {
            window.localStorage.setItem('qbayMatchCenter:' + this.mode + ':' + USER_ID, key);
        } catch (e) {
            /* storage blocked: not needed */
        }
    }

    // ------------------------------------------------------------------ header

    get mode() {
        return this.view ? this.view.mode : 'tab';
    }
    get isTab() {
        return this.mode === 'tab';
    }
    get isCandidate() {
        return this.mode === 'candidate';
    }
    get isClient() {
        return this.mode === 'client';
    }
    get isPerson() {
        return this.mode === 'candidate' || this.mode === 'client' || this.mode === 'job';
    }
    get hasBack() {
        return this.stack.length > 0;
    }
    get backLabel() {
        const last = this.stack[this.stack.length - 1];
        return last ? 'Back to ' + last.title : 'Back';
    }
    get headIcon() {
        return this.isTab ? 'utility:target' : 'utility:user';
    }
    get stageClass() {
        return (this.view && STAGE_PILL[this.view.status]) || 'qb-pill qb-pill-info';
    }
    get phoneHref() {
        return this.view && this.view.phone ? 'tel:' + this.view.phone : null;
    }
    get emailHref() {
        return this.view && this.view.email ? 'mailto:' + this.view.email : null;
    }
    get showJobPicker() {
        return this.isTab || this.isCandidate || this.isClient;
    }
    get jobPickerLabel() {
        return this.isTab ? 'Job' : this.isCandidate ? 'Job for the checklist' : 'Job';
    }
    get jobOptions() {
        const opts = (this.view ? this.view.jobOptions : []).map((o) => ({ label: o.label, value: o.value }));
        if (this.isTab || this.isClient) opts.unshift({ label: 'All open jobs', value: '' });
        return opts;
    }
    get jobValue() {
        return this.jobId || '';
    }
    get canRescore() {
        return !!this.jobId && (this.isTab || this.mode === 'job');
    }
    get nextStepLabel() {
        if (!this.isCandidate || !this.steps || this.activeTile !== 'checklist') return null;
        const s = this.steps.find((x) => !x.done);
        return s ? 'Next: ' + s.label : null;
    }

    handleJob(event) {
        this.jobId = event.detail.value || null;
        this.load(true);
    }

    handleRefresh() {
        this.load(true);
    }

    handleBack() {
        const last = this.stack.pop();
        this.stack = [...this.stack];
        if (!last) return;
        this.contextId = last.contextId;
        this.jobId = last.jobId;
        this.activeTile = last.tile;
        this.load(true);
    }

    pushAndOpen(contextId, jobId, tile) {
        this.stack = [...this.stack, { contextId: this.contextId, jobId: this.jobId, tile: this.activeTile, title: this.view ? this.view.title : 'list' }];
        this.contextId = contextId;
        this.jobId = jobId || null;
        this.activeTile = tile || null;
        this.openMatchId = undefined;
        this.load(!!tile);
    }

    // ------------------------------------------------------------------ tiles

    get tiles() {
        if (!this.view) return [];
        return this.view.tiles.map((t) => ({
            ...t,
            cls: 'tile' + (t.key === this.activeTile ? ' tile-on' : '') + (t.tone ? ' tone-' + t.tone : ''),
            pressed: t.key === this.activeTile ? 'true' : 'false',
            hasBadge: !!t.badge,
            hasProgress: t.progress !== null && t.progress !== undefined,
            barStyle: 'width:' + (t.progress || 0) + '%'
        }));
    }

    handleTile(event) {
        const key = event.currentTarget.dataset.key;
        if (key === this.activeTile) return;
        this.activeTile = key;
        this.openMatchId = undefined;
        if (MATCH_TILES[key]) this.matchFilter = MATCH_TILES[key];
        if (key === 'linkedin' && !this.isCandidate) this.matchFilter = 'unverified';
        if (key === 'jobs' && this.isCandidate) this.matchFilter = 'all';
        this.remember(key);
        this.loadPanel();
    }

    get activeTileLabel() {
        const t = this.view ? this.view.tiles.find((x) => x.key === this.activeTile) : null;
        return t ? t.label : '';
    }

    // ------------------------------------------------------------------ panel switches

    get isMatchPanel() {
        const k = this.activeTile;
        return !!MATCH_TILES[k] || (k === 'linkedin' && !this.isCandidate) || (k === 'jobs' && this.isCandidate);
    }
    get isJobsPanel() {
        return this.activeTile === 'jobs' && !this.isCandidate;
    }
    get isLinkedInPanel() {
        return this.activeTile === 'linkedin' && this.isCandidate;
    }
    get isChecklistPanel() {
        return this.activeTile === 'checklist';
    }
    get isChatterPanel() {
        return this.activeTile === 'chatter';
    }
    get isItemsPanel() {
        return ITEM_TILES.has(this.activeTile);
    }
    get isAutoPanel() {
        return this.activeTile === 'auto';
    }

    // ------------------------------------------------------------------ matches

    get filterButtons() {
        return FILTERS.map((f) => ({
            ...f,
            cls: 'qb-segment-btn' + (f.value === this.matchFilter ? ' is-active' : '')
        }));
    }
    get showFilters() {
        return this.isMatchPanel && !this.isCandidate;
    }

    handleFilter(event) {
        this.matchFilter = event.currentTarget.dataset.value;
        this.openMatchId = undefined;
        this.loadPanel();
    }

    get matchRows() {
        return (this.matches || []).map((m, i) => {
            const open = m.id === this.openMatchId;
            const conflict = m.verdict === 'Mismatch' || m.verdict === 'Resume overstated';
            return {
                ...m,
                rank: i + 1,
                title: this.isCandidate ? m.jobName : m.candidateName,
                subtitle: this.isCandidate ? (m.status || '') : [m.designation, m.experience, m.location].filter((x) => x).join(' · ') + (this.isTab && !this.jobId ? ' · ' + m.jobName : ''),
                ringClass: scoreClass(m.finalScore),
                finalText: m.finalScore === null || m.finalScore === undefined ? '–' : m.finalScore,
                resumeText: m.resumeScore === null || m.resumeScore === undefined ? '–' : m.resumeScore,
                linkedInText: m.linkedInScore === null || m.linkedInScore === undefined ? '–' : m.linkedInScore,
                verdictClass: VERDICT_PILL[m.verdict] || 'qb-pill qb-pill-info',
                stageClass: STAGE_PILL[m.stage] || 'qb-pill qb-pill-info',
                open,
                rowClass: 'mrow' + (open ? ' mrow-open' : ''),
                toggleLabel: open ? 'Hide' : 'Details',
                matchedList: splitList(m.matched),
                missingList: splitList(m.missing),
                hasReasons: !!m.reasons,
                canReview: conflict && !m.reviewed,
                showOpen360: !this.isCandidate,
                showOpenJob: this.isCandidate || this.isClient
            };
        });
    }
    get hasMatches() {
        return this.matchRows.length > 0;
    }

    toggleMatch(event) {
        const id = event.currentTarget.dataset.id;
        this.openMatchId = this.openMatchId === id ? undefined : id;
    }

    matchById(id) {
        return (this.matches || []).find((m) => m.id === id);
    }

    open360(event) {
        const m = this.matchById(event.currentTarget.dataset.id);
        if (m) this.pushAndOpen(m.candidateId, m.jobId, null);
    }

    openJobView(event) {
        const jobId = event.currentTarget.dataset.job;
        if (jobId) this.pushAndOpen(jobId, jobId, 'best');
    }

    async handleReview(event) {
        const id = event.currentTarget.dataset.id;
        await this.run(() => markReviewed({ matchId: id, note: null }), 'Marked as reviewed and noted in Chatter.');
    }

    handlePresent(event) {
        const m = this.matchById(event.currentTarget.dataset.id);
        if (m) this.newPresented(m.candidateId, m.jobId);
    }

    handleSchedule(event) {
        const m = this.matchById(event.currentTarget.dataset.id);
        if (m) this.newInterview(m.candidateId, m.jobId);
    }

    openRecord(event) {
        const id = event.currentTarget.dataset.record;
        if (!id) return;
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId: id, actionName: 'view' } });
    }

    async handleRescore() {
        await this.run(() => rescoreJob({ jobId: this.jobId }), 'Re-scoring started. Refresh in a minute to see new scores.');
    }

    // ------------------------------------------------------------------ jobs

    get jobRows() {
        return (this.jobs || []).map((j) => ({
            ...j,
            bestText: j.best === null || j.best === undefined ? 'no score yet' : 'Final ' + j.best + ' · ' + j.bestVerdict,
            strongClass: j.strong > 0 ? 'num' : 'num num-warn',
            createdText: fmtDate(j.created),
            progressStyle: 'width:' + (j.stepsTotal ? Math.round((100 * j.stepsDone) / j.stepsTotal) : 0) + '%',
            stepsText: j.stepsDone + ' / ' + j.stepsTotal + (j.nextStep ? ' · next: ' + j.nextStep : '')
        }));
    }
    get hasJobs() {
        return this.jobRows.length > 0;
    }

    // ------------------------------------------------------------------ checklist

    get checklistTitle() {
        if (this.isTab && !this.jobId) return 'Steps due today or overdue (50+ candidates)';
        if (this.isCandidate) return 'Hiring checklist';
        return 'Job checklist';
    }
    get isDueList() {
        return this.isTab && !this.jobId;
    }
    get stepRows() {
        return (this.steps || []).map((s) => {
            const by = s.auto ? 'from the record' : s.doneBy ? s.doneBy : '';
            const when = s.doneOn ? fmtDate(s.doneOn) : '';
            return {
                ...s,
                rowKey: (s.candidateId || '') + (s.jobId || '') + s.key,
                boxClass: 'box' + (s.done ? ' box-done' : ''),
                meta: s.done ? [by, when].filter((x) => x).join(' · ') : s.due ? 'due ' + fmtDate(s.due) : '',
                dueClass: s.overdue ? 'qb-pill qb-pill-error' : 'qb-pill qb-pill-warning',
                dueText: s.overdue ? 'overdue' : 'due today',
                showDue: !s.done && (s.overdue || s.dueToday),
                lockTick: s.auto,
                actionLabel: this.actionLabel(s),
                showAction: !!this.actionLabel(s),
                whoText: this.isDueList ? s.candidateName + ' · ' + s.jobName : '',
                showCallForm: this.callFor === s.key + (s.candidateId || '') + (s.jobId || '')
            };
        });
    }
    get hasSteps() {
        return this.stepRows.length > 0;
    }
    get stepsDoneText() {
        const done = (this.steps || []).filter((s) => s.done).length;
        return done + ' of ' + (this.steps || []).length + ' done';
    }
    get needsJobForChecklist() {
        return (this.isCandidate || this.isClient) && !this.checklistJobId;
    }
    // a client page has no job chosen by default: its checklist opens on the newest open job
    get checklistJobId() {
        if (this.jobId) return this.jobId;
        if (this.isClient && this.view && this.view.jobOptions.length) return this.view.jobOptions[0].value;
        return null;
    }
    get checklistJobName() {
        const id = this.checklistJobId;
        const o = id && this.view ? this.view.jobOptions.find((x) => x.value === id) : null;
        return o ? o.label : '';
    }

    actionLabel(s) {
        switch (s.action) {
            case 'LINKEDIN':
                return s.done ? 'Fetch again' : 'Fetch LinkedIn';
            case 'REVIEW':
                return s.done ? null : 'Mark reviewed';
            case 'LOG_CALL':
                return 'Log call';
            case 'SCHEDULE_INTERVIEW':
                return 'Schedule';
            case 'PRESENT':
                return s.done ? 'Open' : 'Present';
            case 'OPEN_PRESENTED':
                return s.presentedId ? 'Open' : null;
            case 'RESCORE':
                return 'Re-score';
            case 'COPY_SHORTLIST':
                return 'Copy shortlist';
            default:
                return null;
        }
    }

    stepFrom(event) {
        const key = event.currentTarget.dataset.key;
        const cand = event.currentTarget.dataset.cand || null;
        const job = event.currentTarget.dataset.job || null;
        return (this.steps || []).find((s) => s.key === key && (s.candidateId || null) === cand && (s.jobId || null) === job);
    }

    async handleTick(event) {
        const s = this.stepFrom(event);
        if (!s || s.auto) return;
        const done = event.target.checked;
        await this.run(() => setStep({ candidateId: s.candidateId || null, jobId: s.jobId, stepKey: s.key, done, note: null }),
            done ? '“' + s.label + '” done.' : '“' + s.label + '” reopened.');
    }

    async handleStepAction(event) {
        const s = this.stepFrom(event);
        if (!s) return;
        switch (s.action) {
            case 'LINKEDIN':
                if (this.isCandidate) this.switchTile('linkedin');
                else this.pushAndOpen(s.candidateId, s.jobId, 'linkedin');
                break;
            case 'REVIEW':
                if (s.matchId) await this.run(() => markReviewed({ matchId: s.matchId, note: null }), 'Marked as reviewed and noted in Chatter.');
                break;
            case 'LOG_CALL':
                this.callFor = s.key + (s.candidateId || '') + (s.jobId || '');
                this.callSubject = 'Screening call';
                this.callNotes = '';
                break;
            case 'SCHEDULE_INTERVIEW':
                this.newInterview(s.candidateId, s.jobId);
                break;
            case 'PRESENT':
                if (s.presentedId) this.openRecordId(s.presentedId);
                else this.newPresented(s.candidateId, s.jobId);
                break;
            case 'OPEN_PRESENTED':
                if (s.presentedId) this.openRecordId(s.presentedId);
                break;
            case 'RESCORE':
                await this.run(() => rescoreJob({ jobId: s.jobId }), 'Re-scoring started.');
                break;
            case 'COPY_SHORTLIST':
                await this.copyShortlist(s.jobId);
                break;
            default:
        }
    }

    handleCallSubject(event) {
        this.callSubject = event.target.value;
    }
    handleCallNotes(event) {
        this.callNotes = event.target.value;
    }
    cancelCall() {
        this.callFor = undefined;
    }
    async saveCall(event) {
        const s = this.stepFrom(event);
        if (!s) return;
        await this.run(() => logCall({ candidateId: s.candidateId, jobId: s.jobId, subject: this.callSubject, comments: this.callNotes }),
            'Call logged and “' + s.label + '” ticked.');
    }

    async copyShortlist(jobId) {
        this.busy = true;
        try {
            const text = await shortlistText({ jobId, markSent: true });
            this.shortlist = text;
            try {
                await navigator.clipboard.writeText(text);
                this.toast('Shortlist copied', 'Paste it into your email to the client. “Shortlist sent” is ticked.', 'success');
            } catch (e) {
                this.toast('Shortlist ready', 'Copy it from the box below. “Shortlist sent” is ticked.', 'info');
            }
            const keep = this.shortlist;
            await this.reloadKeepingPanel();
            this.shortlist = keep;
        } catch (e) {
            this.toast('Could not build the shortlist', errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }
    closeShortlist() {
        this.shortlist = undefined;
    }

    // ------------------------------------------------------------------ chatter

    get canPost() {
        return !this.isTab;
    }
    get postDisabled() {
        return this.busy || !this.postText || !this.postText.trim();
    }
    get postRows() {
        return (this.posts || []).map((p) => ({
            ...p,
            when: fmtDate(p.createdOn, true),
            showParent: this.isTab,
            counts: [p.comments ? p.comments + ' comments' : null, p.likes ? p.likes + ' likes' : null].filter((x) => x).join(' · ')
        }));
    }
    get hasPosts() {
        return this.postRows.length > 0;
    }
    handlePostText(event) {
        this.postText = event.target.value;
    }
    handleMention(event) {
        this.mentionUserId = event.detail.recordId || null;
    }
    async handlePost() {
        const text = this.postText;
        const ok = await this.run(() => postToFeed({ parentId: this.contextId, text, mentionUserId: this.mentionUserId || null }), 'Posted to Chatter.');
        if (ok) {
            this.postText = '';
            this.mentionUserId = null;
            const picker = this.template.querySelector('lightning-record-picker');
            if (picker) picker.clearSelection();
        }
    }

    // ------------------------------------------------------------------ items (interviews, pipeline, files, activity)

    get itemRows() {
        return (this.items || []).map((i) => ({
            ...i,
            when: fmtDate(i.whenOn, i.kind !== 'File'),
            pillClass: STAGE_PILL[i.status] || 'qb-pill qb-pill-info',
            isFile: i.kind === 'File' ? 'true' : 'false',
            kindIcon: { Interview: 'utility:event', 'Client interview': 'utility:event', Presented: 'utility:share', File: 'utility:file', Call: 'utility:call', Email: 'utility:email', WhatsApp: 'utility:chat' }[i.kind] || 'utility:record',
            canOpen360: !this.isCandidate && !!i.candidateId
        }));
    }
    get hasItems() {
        return this.itemRows.length > 0;
    }
    get itemsEmptyText() {
        const k = this.activeTile;
        if (k === 'documents') return 'No files on this record yet.';
        if (k === 'activity') return 'No calls, emails or WhatsApp messages logged yet.';
        if (k === 'interviews') return 'No interviews in this period.';
        return 'Nothing here yet.';
    }
    get itemsActionLabel() {
        if (this.activeTile === 'interviews' && this.isCandidate) return 'Schedule interview';
        if (this.activeTile === 'activity' && this.isCandidate) return 'Log call';
        if (this.activeTile === 'pipeline' && this.isCandidate && this.jobId) return 'Present to client';
        return null;
    }
    handleItemsAction() {
        if (this.activeTile === 'interviews') this.newInterview(this.contextId, this.jobId);
        else if (this.activeTile === 'pipeline') this.newPresented(this.contextId, this.jobId);
        else if (this.activeTile === 'activity') {
            this.switchTile('checklist');
        }
    }
    openItem(event) {
        const id = event.currentTarget.dataset.record;
        const isFile = event.currentTarget.dataset.file === 'true';
        if (isFile) {
            this[NavigationMixin.Navigate]({ type: 'standard__namedPage', attributes: { pageName: 'filePreview' }, state: { selectedRecordId: id } });
        } else {
            this.openRecordId(id);
        }
    }
    openItem360(event) {
        this.pushAndOpen(event.currentTarget.dataset.cand, event.currentTarget.dataset.job || null, null);
    }

    // ------------------------------------------------------------------ automations

    get autoRows() {
        const a = this.automation;
        if (!a) return [];
        return [
            { label: 'Nightly matching (2 AM)', value: a.nightly + (a.nextRun ? ' · next ' + fmtDate(a.nextRun, true) : '') },
            { label: 'Scoring running now', value: a.running ? 'Yes' : 'No' },
            { label: 'Waiting for AI', value: String(a.waiting) },
            { label: 'AI job-fit calls today', value: String(a.aiCallsToday) },
            { label: 'LinkedIn AI checks today', value: String(a.linkedInScoredToday) },
            { label: 'Estimated AI cost today', value: '≈ ₹' + Math.round(a.costToday) },
            { label: 'My LinkedIn fetches today', value: a.fetchesToday + ' / ' + a.fetchLimit },
            { label: 'Scoring errors', value: String(a.errors) }
        ];
    }
    get errorRows() {
        return this.automation ? this.automation.errorRows.map((r) => ({ ...r, text: r.candidateName + ' · ' + r.jobName })) : [];
    }
    get hasErrorRows() {
        return this.errorRows.length > 0;
    }
    get nightlyOff() {
        return this.automation && this.automation.nightly !== 'On';
    }

    // ------------------------------------------------------------------ helpers

    switchTile(key) {
        this.activeTile = key;
        this.remember(key);
        this.loadPanel();
    }

    newInterview(candidateId, jobId) {
        const defaults = { Candidate_Name__c: candidateId };
        if (jobId) defaults.Opportunity__c = jobId;
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: 'Interview__c', actionName: 'new' },
            state: { defaultFieldValues: encodeDefaultFieldValues(defaults), navigationLocation: 'RELATED_LIST' }
        });
    }

    newPresented(candidateId, jobId) {
        const today = new Date().toISOString().slice(0, 10);
        const defaults = { Candidate_Name__c: candidateId, Status__c: 'Presented', Presented_To_Client__c: true, Presented_Date__c: today, Presented_By__c: USER_ID };
        if (jobId) defaults.Opportunity__c = jobId;
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: 'Presented_Candidate__c', actionName: 'new' },
            state: { defaultFieldValues: encodeDefaultFieldValues(defaults), navigationLocation: 'RELATED_LIST' }
        });
    }

    openRecordId(id) {
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId: id, actionName: 'view' } });
    }

    async reloadKeepingPanel() {
        const open = this.openMatchId;
        await this.load(true);
        this.openMatchId = open;
    }

    async run(fn, successMessage) {
        this.busy = true;
        try {
            await fn();
            if (successMessage) this.toast(successMessage, '', 'success');
            await this.reloadKeepingPanel();
            return true;
        } catch (e) {
            this.toast('Could not finish that', errorText(e), 'error');
            return false;
        } finally {
            this.busy = false;
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
