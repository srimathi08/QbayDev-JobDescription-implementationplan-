import { LightningElement } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import search from '@salesforce/apex/CandidateSearchController.search';
import summarize from '@salesforce/apex/CandidateSearchController.summarize';
import candidate360 from '@salesforce/apex/CandidateSearchController.candidate360';
import plan from '@salesforce/apex/DataAskService.plan';
import askChecked from '@salesforce/apex/DataAskService.askChecked';
import deleteRecord from '@salesforce/apex/MagicSearchActions.deleteRecord';
import LightningConfirm from 'lightning/confirm';

const PAGE_SIZE = 10;
// 17-12-2026: records with their own screen in Candidate Matching (Accounts / Opportunities / Leads)
const CM_TAB = 'Candidate_Matching';
const CM_VIEWS = { Account: 'accounts', Opportunity: 'opps', Lead: 'leads' };
// fix 4 (09-12-2026): the AI answer gives up waiting after 30 seconds
const AI_TIMEOUT_MS = 30000;
const LOCATION_STOP = new Set(['the', 'and', 'for', 'with', 'who', 'top', 'best', 'role', 'senior', 'junior', 'years', 'year', 'developer', 'compare', 'these', 'them']);
const EXAMPLES = [
    'How many opportunities were created last week?',
    'Salesforce developer Chennai 5+ years',
    'Interviews scheduled this month',
    'Clients added this year',
    'Candidates with Platform Developer certification'
];
const ASK_EXAMPLES = ['Who is the best fit for a senior LWC role?', 'Compare the top 3', 'Who has the most certifications?'];

/**
 * Magic Search v3 (27-11-2026): one box for every question.
 *  - People search ("Salesforce developer Chennai 5+ years"): ranked candidates, Ask AI, Candidate 360 view.
 *  - Data question ("How many opportunities were created last week?"): Einstein writes a query from the
 *    real field list of the matching objects; it runs with the user's own access (DataAskService).
 */
export default class SearchablityUsingAi extends NavigationMixin(LightningElement) {
    searchKey = '';
    lastQuery = '';
    types = ['Candidates'];
    mode; // 'people' | 'data'
    // people
    results = [];
    keywords = [];
    minYears;
    page = 1;
    question = '';
    answerHtml = '';
    answerLoading = false;
    // data
    dataAnswer;
    // fix 3: how the question was read, and a visible note when the search changed course
    routeText = '';
    // 17-12-2026: how a people search picked its results when no skill was named
    peopleNote = '';
    switchNote = '';
    // fix 4: AI answer progress
    answerProgress = '';
    _answerTimer;
    _answerToken = 0;
    // 16-12-2026: voice search (c-qb-voice-input, browser speech recognition, no Apex)
    voiceNote = '';
    // 16-12-2026: reply to a greeting / small talk (plan kind 'chat'), nothing searched
    chatReply = '';
    // 16-12-2026: the rules could not tell people from records (plan kind 'unclear'): the user picks
    unclearText = '';
    // 17-12-2026: confirm before searching when a wrong guess is likely (voice, no skill named, long, AI query)
    pendingPlan;
    confirmText = '';
    confirmReason = '';
    heardText = '';
    _fromVoice = false;
    _skipConfirm = false;
    // 17-12-2026: create / edit / delete asked in Magic Search (plan kind 'action')
    actionPlan;
    actionNote = '';
    // shared
    searched = false;
    isLoading = false;
    loadingText = '';
    errorMessage = '';
    // 360
    profile;
    profileLoading = false;
    showProfile = false;

    typeOptions = [
        { label: 'Candidates', value: 'Candidates' },
        { label: 'Employees', value: 'Employee' },
        { label: 'Contractors', value: 'Contractor' }
    ];

    // ---------------- view state ----------------

    get typeButtons() {
        return this.typeOptions.map((o) => ({
            ...o,
            cls: 'qb-segment-btn' + (this.types.includes(o.value) ? ' is-active' : ''),
            pressed: this.types.includes(o.value) ? 'true' : 'false'
        }));
    }
    // 16-12-2026: the people filter only matters for people searches; hidden while a records / setup answer is shown
    get showPeopleFilter() {
        return this.mode !== 'data';
    }
    get examples() {
        return EXAMPLES.map((e) => ({ label: e }));
    }
    get askExamples() {
        return ASK_EXAMPLES.map((e) => ({ label: e }));
    }
    get searchDisabled() {
        return this.isLoading || !this.searchKey || !this.searchKey.trim();
    }
    get isPeople() {
        return this.mode === 'people' && this.results.length > 0;
    }
    get isData() {
        return this.mode === 'data' && !!this.dataAnswer && this.dataAnswer.totalCount > 0;
    }
    get showStart() {
        return !this.searched && !this.isLoading;
    }
    get noResults() {
        return this.searched && !this.isLoading && !this.errorMessage
            && ((this.mode === 'people' && this.results.length === 0) || (this.mode === 'data' && this.dataAnswer && this.dataAnswer.totalCount === 0));
    }
    get showClear() {
        return this.searched || !!this.searchKey;
    }
    get understoodText() {
        if (this.mode === 'data') {
            if (!this.dataAnswer) {
                return '';
            }
            return this.dataAnswer.understood || this.dataAnswer.note || '';
        }
        const parts = [];
        if (this.keywords.length) {
            parts.push('keywords: ' + this.keywords.join(', '));
        }
        if (this.minYears !== undefined && this.minYears !== null) {
            parts.push(`at least ${this.minYears} years of experience`);
        }
        const own = parts.length ? 'Searched people for ' + parts.join('; ') + '.' : '';
        return [this.routeText, own, this.peopleNote].filter((x) => x).join(' ');
    }
    get countText() {
        const n = this.results.length;
        return `${n} ${n === 1 ? 'person' : 'people'}` + (n >= 100 ? ' (top 100)' : '');
    }
    get askDisabled() {
        return this.answerLoading || this.results.length === 0;
    }

    // ---------------- people: paging and cards ----------------

    get pageCount() {
        return Math.max(1, Math.ceil(this.results.length / PAGE_SIZE));
    }
    get pageRows() {
        const start = (this.page - 1) * PAGE_SIZE;
        const total = this.keywords.length;
        return this.results.slice(start, start + PAGE_SIZE).map((r) => ({
            ...r,
            url: `/${r.id}`,
            resumeUrl: r.resumeId ? `/lightning/r/ContentDocument/${r.resumeId}/view` : null,
            initials: this.initials(r.name),
            experienceText: r.experience !== undefined && r.experience !== null ? `${r.experience} yrs` : 'Exp. not given',
            matchText: total ? `${r.score}/${total} match` : '',
            matchWords: total ? r.matched.join(', ') : '',
            matchClass: total && r.score === total ? 'qb-pill qb-pill-success' : 'qb-pill',
            hasSkills: r.skills && r.skills.length > 0,
            hasCerts: r.certifications && r.certifications.length > 0,
            meta: [r.designation, r.location, r.organization].filter((x) => x).join(' · ')
        }));
    }
    get showPager() {
        return this.results.length > PAGE_SIZE;
    }
    get pageText() {
        return `Page ${this.page} of ${this.pageCount}`;
    }
    get prevDisabled() {
        return this.page <= 1;
    }
    get nextDisabled() {
        return this.page >= this.pageCount;
    }
    handlePrev() {
        if (this.page > 1) {
            this.page -= 1;
        }
    }
    handleNext() {
        if (this.page < this.pageCount) {
            this.page += 1;
        }
    }

    // ---------------- data answer table ----------------

    get dataTitle() {
        return this.dataAnswer ? this.dataAnswer.title : '';
    }
    get dataCountText() {
        if (!this.dataAnswer) {
            return '';
        }
        const n = this.dataAnswer.totalCount;
        const shown = this.dataAnswer.rows.length;
        return `${n} ${n === 1 ? 'record' : 'records'}` + (n > shown ? ` · showing the first ${shown}` : '');
    }
    get dataColumns() {
        if (!this.dataAnswer) {
            return [];
        }
        return this.dataAnswer.columns.map((c) => {
            if (c.type === 'name') {
                return { label: c.label, fieldName: 'recordUrl', type: 'url', typeAttributes: { label: { fieldName: c.fieldName }, target: '_blank' } };
            }
            if (c.type === 'date') {
                return { label: c.label, fieldName: c.fieldName, type: 'date-local', typeAttributes: { day: '2-digit', month: 'short', year: 'numeric' } };
            }
            if (c.type === 'datetime') {
                return { label: c.label, fieldName: c.fieldName, type: 'date', typeAttributes: { day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' } };
            }
            return { label: c.label, fieldName: c.fieldName, type: c.type };
        });
    }
    get dataRows() {
        return this.dataAnswer ? this.dataAnswer.rows : [];
    }
    get hasDataRows() {
        return this.dataRows.length > 0;
    }
    get querySoql() {
        return this.dataAnswer ? this.dataAnswer.soql : '';
    }
    get howText() {
        if (!this.dataAnswer) {
            return '';
        }
        if (this.dataAnswer.source === 'setup') {
            return 'Read from the org setup - no AI call. You only see what your own access allows.';
        }
        return this.dataAnswer.usedAi
            ? 'Einstein wrote this query from your question (1 AI call). It ran with your own access.'
            : 'Read by rules from your question - no AI call. It ran with your own access.';
    }
    // fix 13: open the same records as a standard list view (filters, sorting, inline edit, Chatter on each record)
    get hasListView() {
        const a = this.dataAnswer;
        return !!(a && a.source !== 'setup' && (a.listViewApiName || CM_VIEWS[a.objectApiName]));
    }
    // 17-12-2026: accounts, opportunities and leads open in Candidate Matching's own screens
    get opensInCm() {
        return !!(this.dataAnswer && CM_VIEWS[this.dataAnswer.objectApiName]);
    }
    get listViewButton() {
        const a = this.dataAnswer;
        if (!a) {
            return '';
        }
        if (this.opensInCm) {
            return a.listViewExact ? 'Open list view: ' + a.listViewLabel : 'Open in Candidate Matching';
        }
        return 'Open list view: ' + a.listViewLabel;
    }
    get listViewHint() {
        const a = this.dataAnswer;
        if (!a || a.listViewExact) {
            return '';
        }
        if (this.opensInCm) {
            return 'Opens the ' + a.objectLabel + ' screen in Candidate Matching' + (a.recordTypeDeveloperName ? ' on the matching tab' : '')
                + '. Use its filters to narrow it, or create a list view there.';
        }
        return 'No list view has this exact filter yet, so this opens "' + a.listViewLabel + '". Use its filter panel to narrow it.';
    }
    handleOpenListView() {
        const a = this.dataAnswer;
        if (this.opensInCm) {
            this.openInCm(a.objectApiName, {
                c__lv: a.listViewExact ? a.listViewApiName : undefined,
                c__rt: a.recordTypeDeveloperName || undefined
            });
            return;
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: a.objectApiName, actionName: 'list' },
            state: { filterName: a.listViewApiName }
        });
    }
    openInCm(objectApiName, extra) {
        const state = { c__view: CM_VIEWS[objectApiName] };
        Object.keys(extra || {}).forEach((k) => {
            if (extra[k]) {
                state[k] = extra[k];
            }
        });
        this[NavigationMixin.Navigate]({ type: 'standard__navItemPage', attributes: { apiName: CM_TAB }, state });
    }

    // ---------------- 17-12-2026: create / edit / delete ----------------
    get showAction() {
        return !!this.actionPlan;
    }
    get actionText() {
        return this.actionPlan ? this.actionPlan.message : '';
    }
    get actionCanCreate() {
        return !!this.actionPlan && this.actionPlan.action === 'create';
    }
    get actionIsDelete() {
        return !!this.actionPlan && this.actionPlan.action === 'delete';
    }
    get actionMatches() {
        if (!this.actionPlan || !this.actionPlan.matches) {
            return [];
        }
        const del = this.actionIsDelete;
        return this.actionPlan.matches.map((m) => ({
            ...m,
            label: m.detail ? m.name + ' · ' + m.detail : m.name,
            buttonLabel: del ? 'Delete' : 'Edit',
            variant: del ? 'destructive' : 'brand'
        }));
    }
    get hasActionMatches() {
        return this.actionMatches.length > 0;
    }
    get createButton() {
        const p = this.actionPlan;
        return p ? 'Open the New ' + p.objectLabel + ' form' : '';
    }
    handleActionCreate() {
        const p = this.actionPlan;
        if (CM_VIEWS[p.objectApiName]) {
            this.openInCm(p.objectApiName, { c__new: '1', c__rt: p.recordTypeDeveloperName });
            return;
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: p.objectApiName, actionName: 'new' },
            state: p.recordTypeId ? { recordTypeId: p.recordTypeId } : {}
        });
    }
    handleActionOpen(event) {
        const id = event.currentTarget.dataset.id;
        const p = this.actionPlan;
        if (CM_VIEWS[p.objectApiName]) {
            this.openInCm(p.objectApiName, { c__rec: id });
            return;
        }
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId: id, actionName: 'view' } });
    }
    async handleActionDo(event) {
        const id = event.currentTarget.dataset.id;
        const p = this.actionPlan;
        const match = p.matches.find((m) => m.id === id) || {};
        if (p.action === 'edit') {
            if (CM_VIEWS[p.objectApiName]) {
                // the record's panel in Candidate Matching, where it is edited with its own layout
                this.openInCm(p.objectApiName, { c__rec: id });
            } else {
                this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId: id, actionName: 'edit' } });
            }
            return;
        }
        const ok = await LightningConfirm.open({
            label: 'Delete ' + p.objectLabel,
            message: 'Delete "' + match.name + '"? It goes to the Recycle Bin, where an admin can restore it for 15 days.',
            theme: 'error'
        });
        if (!ok) {
            return;
        }
        try {
            await deleteRecord({ recordId: id });
            this.actionNote = 'Deleted "' + match.name + '". It is in the Recycle Bin for 15 days.';
            this.actionPlan = { ...p, matches: p.matches.filter((m) => m.id !== id) };
        } catch (e) {
            this.actionNote = this.errorText(e);
        }
    }

    // ---------------- actions ----------------

    handleSearchChange(event) {
        this.searchKey = event.target.value;
    }
    // ---------------- voice ----------------
    // The spoken words fill the box live; when the speaker stops, the same search runs as for typed text.
    handleVoiceInterim(event) {
        this.voiceNote = '';
        this.searchKey = event.detail.text;
    }
    handleVoiceResult(event) {
        this.voiceNote = '';
        this.searchKey = event.detail.text;
        // 17-12-2026: speech can mishear, so a voice question is always confirmed first
        this._fromVoice = true;
        this.runSearch();
    }
    handleVoiceError(event) {
        this.voiceNote = event.detail.message;
    }
    handleKeyUp(event) {
        if (event.key === 'Enter' && !this.searchDisabled) {
            this.runSearch();
        }
    }
    handleTypeClick(event) {
        const v = event.currentTarget.dataset.value;
        const next = this.types.includes(v) ? this.types.filter((t) => t !== v) : [...this.types, v];
        this.types = next.length ? next : ['Candidates'];
        if (this.searched && this.mode === 'people') {
            this._skipConfirm = true;
            this.runSearch();
        }
    }
    handleExample(event) {
        this.searchKey = event.currentTarget.dataset.label;
        this.runSearch();
    }
    handleClear() {
        this.searchKey = '';
        this.lastQuery = '';
        this.mode = undefined;
        this.results = [];
        this.keywords = [];
        this.minYears = null;
        this.dataAnswer = undefined;
        this.peopleNote = '';
        this.routeText = '';
        this.switchNote = '';
        this.voiceNote = '';
        this.chatReply = '';
        this.unclearText = '';
        this.clearConfirm();
        this.searched = false;
        this.errorMessage = '';
        this.question = '';
        this.answerHtml = '';
        this.page = 1;
    }

    async runSearch() {
        if (this.searchDisabled) {
            return;
        }
        const q = this.searchKey.trim();
        const fromVoice = this._fromVoice;
        const skipConfirm = this._skipConfirm;
        this._fromVoice = false;
        this._skipConfirm = false;
        this.lastQuery = q;
        this.isLoading = true;
        this.loadingText = 'Understanding your question...';
        this.errorMessage = '';
        this.chatReply = '';
        this.unclearText = '';
        this.clearConfirm();
        this.answerHtml = '';
        this.dataAnswer = undefined;
        this.peopleNote = '';
        this.results = [];
        this.routeText = '';
        this.switchNote = '';
        try {
            const p = await plan({ question: q });
            this.routeText = p.understood || '';
            if (p.kind === 'chat') {
                // 16-12-2026: a greeting / small talk is not searched; the suggestions stay on screen
                this.chatReply = p.understood;
                this.routeText = '';
                this.mode = undefined;
                this.searched = false;
                return;
            }
            if (p.kind === 'action') {
                // 17-12-2026: nothing is changed here - the user opens the form or picks the record
                this.actionPlan = p.action;
                this.routeText = '';
                this.mode = undefined;
                this.searched = false;
                return;
            }
            if (p.kind === 'unclear') {
                // 16-12-2026: no guess - the user says whether it is people or records
                this.unclearText = p.understood;
                this.routeText = '';
                this.mode = undefined;
                this.searched = false;
                return;
            }
            // 17-12-2026: show what was understood and wait for "Yes, search"
            if ((p.confirm || fromVoice) && !skipConfirm) {
                this.pendingPlan = { q, p };
                this.confirmText = this.describePlan(p);
                this.confirmReason = p.confirmReason || 'You asked by voice, so please check that I heard you right.';
                this.heardText = fromVoice ? q : '';
                this.routeText = '';
                this.mode = undefined;
                this.searched = false;
                return;
            }
            // a plan the user already confirmed (voice / long / no skill) may still use Einstein only after a click
            this.searched = await this.execute(q, p, false);
        } catch (e) {
            this.errorMessage = this.errorText(e);
            this.searched = true;
        } finally {
            this.isLoading = false;
        }
    }

    // 22-12-2026 (CM-MSR-008): Einstein runs only after "Yes, search"; the server refuses it otherwise
    async askRecords(q, p, aiAllowed) {
        const a = await askChecked({ question: q, aiAllowed: !!aiAllowed });
        if (a && a.needsAiConfirm) {
            const plan = { ...(p || {}), kind: 'data', understood: a.understood, confirmReason: a.confirmReason, usesAi: true };
            this.pendingPlan = { q, p: plan, aiAllowed: true };
            this.confirmText = this.describePlan(plan);
            this.confirmReason = a.confirmReason;
            this.heardText = '';
            this.routeText = '';
            this.mode = undefined;
            return false;
        }
        this.dataAnswer = a;
        this.mode = 'data';
        return true;
    }

    async execute(q, p, aiAllowed) {
        if (p.kind === 'data') {
            this.loadingText = p.understood ? p.understood + ' Searching...' : 'Searching your records...';
            try {
                if (!(await this.askRecords(q, p, aiAllowed))) {
                    return false;
                }
            } catch (e) {
                // fix 3: no silent switch - say that it became a people search, and why
                if (this.errorText(e).includes('which records')) {
                    this.switchNote = 'This did not name a kind of record (for example accounts, opportunities, leads, cases), so it was searched as a people search instead.';
                    this.routeText = '';
                    await this.peopleSearch(q, p.recordTypes);
                } else {
                    throw e;
                }
            }
        } else {
            await this.peopleSearch(q, p.recordTypes);
        }
        return true;
    }

    // ---------------- 17-12-2026: confirm before searching ----------------
    describePlan(p) {
        if (p.kind !== 'people') {
            return p.understood || 'Search your records for this question.';
        }
        const names = { Candidates: 'candidates', Employee: 'employees', Contractor: 'contractors' };
        const types = (p.recordTypes && p.recordTypes.length ? p.recordTypes : this.types).map((t) => names[t] || t);
        const kw = p.keywords || [];
        let text = 'Find ' + types.join(', ') + (kw.length ? ' with: ' + kw.join(', ') : ', strongest profiles first');
        if (p.minYears !== undefined && p.minYears !== null) {
            text += `, at least ${p.minYears} years of experience`;
        }
        return text + '.';
    }
    get showConfirm() {
        return !!this.pendingPlan;
    }
    clearConfirm() {
        this.actionPlan = undefined;
        this.actionNote = '';
        this.pendingPlan = undefined;
        this.confirmText = '';
        this.confirmReason = '';
        this.heardText = '';
    }
    async handleConfirmYes() {
        const { q, p } = this.pendingPlan;
        this.clearConfirm();
        this.routeText = p.understood || '';
        this.errorMessage = '';
        this.isLoading = true;
        let done = true;
        try {
            // "Yes, search" is the user's consent for the Einstein call shown in the confirmation
            done = await this.execute(q, p, p.kind === 'data' && p.usesAi === true);
        } catch (e) {
            this.errorMessage = this.errorText(e);
        } finally {
            this.searched = done;
            this.isLoading = false;
        }
    }
    handleConfirmChange() {
        this.clearConfirm();
        const box = this.template.querySelector('.command-input');
        if (box) {
            box.focus();
            box.select();
        }
    }

    // ---------------- 17-12-2026: recommended next searches ----------------
    get recommendations() {
        if (!this.searched || this.isLoading || this.errorMessage) {
            return [];
        }
        let list = [];
        if (this.mode === 'people') {
            list = this.peopleRecommendations();
        } else if (this.mode === 'data' && this.dataAnswer) {
            list = this.dataRecommendations();
        }
        const asked = (this.lastQuery || '').toLowerCase().trim();
        const seen = new Set();
        return list
            .filter((r) => {
                const key = (r.query || r.action).toLowerCase();
                if (key === asked || seen.has(key)) {
                    return false;
                }
                seen.add(key);
                return true;
            })
            .slice(0, 6)
            .map((r, i) => ({ ...r, key: 'rec' + i, label: r.label || r.query }));
    }
    get hasRecommendations() {
        return this.recommendations.length > 0;
    }
    peopleRecommendations() {
        const kw = this.keywords || [];
        const base = kw.join(' ');
        const hasYears = this.minYears !== undefined && this.minYears !== null;
        const years = hasYears ? ` ${this.minYears}+ years` : '';
        const out = [];
        const used = (w) => kw.some((k) => w.includes(k) || k.includes(w));
        if (this.results.length) {
            // skills most of these people have that were not asked for
            const skillCount = new Map();
            const placeCount = new Map();
            this.results.slice(0, 20).forEach((r) => {
                (r.skills || []).forEach((s) => skillCount.set(s, (skillCount.get(s) || 0) + 1));
                const place = (r.location || '').split(',')[0].trim();
                if (place) {
                    placeCount.set(place, (placeCount.get(place) || 0) + 1);
                }
            });
            [...skillCount.entries()]
                .filter(([s]) => !used(s.toLowerCase()))
                .sort((a, b) => b[1] - a[1])
                .slice(0, 3)
                .forEach(([s]) => out.push({ query: `${base} ${s}${years}`.trim(), icon: 'utility:add' }));
            const place = [...placeCount.entries()].filter(([p]) => !used(p.toLowerCase())).sort((a, b) => b[1] - a[1])[0];
            if (place && kw.length) {
                out.push({ query: `${base} ${place[0]}${years}`.trim(), icon: 'utility:location' });
            }
            if (!hasYears && kw.length) {
                out.push({ query: `${base} 5+ years`, icon: 'utility:clock' });
            }
        } else {
            // nothing found: widen the search
            if (kw.length > 1) {
                out.push({ query: `${kw.slice(0, -1).join(' ')}${years}`, icon: 'utility:undo' });
            }
            if (hasYears && kw.length) {
                out.push({ query: base, label: `${base} (any experience)`, icon: 'utility:undo' });
            }
        }
        if (!this.types.includes('Employee') || !this.types.includes('Contractor')) {
            out.push({ action: 'all-types', label: 'Also search employees and contractors', icon: 'utility:people' });
        }
        return out;
    }
    dataRecommendations() {
        const a = this.dataAnswer;
        const x = a.objectLabel || '';
        if (a.source === 'setup') {
            const objectTopics = {
                FIELDS: 'fields of', RECORD_TYPES: 'record types of', PICKLIST: 'picklist values of', LIST_VIEWS: 'list views of'
            };
            if (objectTopics[a.setupTopic] && x) {
                return ['fields of', 'required fields of', 'record types of', 'picklist values of', 'list views of']
                    .filter((t) => t !== objectTopics[a.setupTopic])
                    .map((t) => ({ query: `${t} ${x}`, icon: 'utility:setup' }))
                    .concat([{ query: `${x} created this month`, icon: 'utility:record_lookup' }]);
            }
            const related = {
                OBJECTS: ['show all reports', 'email templates'],
                REPORTS: ['which dashboards do we have', 'list all custom objects'],
                DASHBOARDS: ['show all reports'],
                EMAIL_TEMPLATES: ['show all reports'],
                USERS: ['what profiles are in the org', 'show the role hierarchy', 'how many licenses are used'],
                PROFILES: ['list permission sets', 'how many active users are there'],
                ROLES: ['how many active users are there', 'what profiles are in the org'],
                PERMISSION_SETS: ['what profiles are in the org'],
                QUEUES: ['public groups'],
                GROUPS: ['which queues are there'],
                FLOWS: ['list apex triggers', 'list apex classes'],
                APEX_CLASSES: ['list apex triggers', 'show active flows'],
                APEX_TRIGGERS: ['list apex classes', 'show active flows'],
                LICENSES: ['how many active users are there', 'org details'],
                ORG: ['how many licenses are used', 'how many active users are there']
            };
            return (related[a.setupTopic] || []).map((q) => ({ query: q, icon: 'utility:setup' }));
        }
        if (!x) {
            return [];
        }
        return [
            { query: `${x} created this week`, icon: 'utility:date_input' },
            { query: `${x} created this month`, icon: 'utility:date_input' },
            { query: `my ${x}`, icon: 'utility:user' },
            { query: `fields of ${x}`, icon: 'utility:setup' }
        ];
    }
    handleRecommend(event) {
        const { query, action } = event.currentTarget.dataset;
        if (action === 'all-types') {
            this.types = ['Candidates', 'Employee', 'Contractor'];
            this.searchKey = this.lastQuery;
        } else {
            this.searchKey = query;
        }
        // a recommendation is already clear, so it runs straight away
        this._skipConfirm = true;
        this.runSearch();
    }

    // 16-12-2026: the answer to the "people or records?" question
    async handleUnclearPeople() {
        await this.runChosen(() => this.peopleSearch(this.lastQuery, []));
    }
    async handleUnclearRecords() {
        await this.runChosen(async () => {
            this.loadingText = 'Searching your records...';
            return this.askRecords(this.lastQuery, { kind: 'data', recordTypes: [] }, false);
        });
    }
    async runChosen(work) {
        this.unclearText = '';
        this.errorMessage = '';
        this.isLoading = true;
        let done = true;
        try {
            done = (await work()) !== false;
        } catch (e) {
            this.errorMessage = this.errorText(e);
        } finally {
            this.searched = done;
            this.isLoading = false;
        }
    }

    async peopleSearch(q, recordTypes) {
        this.loadingText = 'Searching people...';
        // fix 1: "employees with Oracle" searches the Employee record type
        if (recordTypes && recordTypes.length) {
            this.types = [...recordTypes];
        }
        const resp = await search({ query: q, recordTypes: this.types });
        this.mode = 'people';
        this.results = resp.results || [];
        this.keywords = resp.keywords || [];
        this.minYears = resp.minYears;
        this.peopleNote = resp.note || '';
        this.page = 1;
    }

    // ---------------- ask AI about people results ----------------

    handleQuestion(event) {
        this.question = event.target.value;
    }
    handleAskKeyUp(event) {
        if (event.key === 'Enter' && !this.askDisabled) {
            this.handleAsk();
        }
    }
    handleAskExample(event) {
        this.question = event.currentTarget.dataset.label;
        this.handleAsk();
    }
    async handleAsk() {
        this.answerLoading = true;
        this.answerHtml = '';
        const q = this.question && this.question.trim() ? this.question.trim() : 'Summarise these results: ' + this.lastQuery;
        // fix 4: a place named in the search or the question narrows the people first (CM-TC-032), so Einstein
        // ranks only people in that place and reads fewer profiles
        const people = this.peopleForAsk(q + ' ' + this.lastQuery);
        const token = ++this._answerToken;
        const started = Date.now();
        const tick = () => {
            const s = Math.round((Date.now() - started) / 1000);
            this.answerProgress = `Einstein is reading ${Math.min(people.list.length, 20)} profile${people.list.length === 1 ? '' : 's'}`
                + (people.place ? ` in ${people.place}` : '') + `... ${s} s`;
        };
        tick();
        this.stopAnswerTimer();
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._answerTimer = setInterval(tick, 1000);
        let timeoutId;
        const timeout = new Promise((resolve, reject) => {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            timeoutId = setTimeout(() => reject(new Error('Einstein did not answer within 30 seconds. Please try again, or ask about fewer people.')), AI_TIMEOUT_MS);
        });
        try {
            const html = await Promise.race([summarize({ query: q, accountIds: people.list.map((r) => r.id) }), timeout]);
            if (token === this._answerToken) {
                this.answerHtml = (people.place ? `<p><em>Only people in ${people.place} were compared (${people.list.length} of ${this.results.length}).</em></p>` : '') + html;
            }
        } catch (e) {
            if (token === this._answerToken) {
                this.answerHtml = `<p>${this.errorText(e)}</p>`;
            }
        } finally {
            clearTimeout(timeoutId);
            if (token === this._answerToken) {
                this.stopAnswerTimer();
                this.answerLoading = false;
            }
        }
    }

    /** Fix 4: the results whose location contains a place word of the question; all results when no place matches. */
    peopleForAsk(text) {
        const all = this.results;
        const words = (text || '').toLowerCase().split(/[^a-z]+/).filter((w) => w.length >= 3 && !LOCATION_STOP.has(w));
        for (const w of words) {
            const inPlace = all.filter((r) => r.location && r.location.toLowerCase().includes(w));
            if (inPlace.length > 0 && inPlace.length < all.length) {
                return { list: inPlace, place: w.charAt(0).toUpperCase() + w.slice(1) };
            }
        }
        return { list: all, place: '' };
    }

    stopAnswerTimer() {
        if (this._answerTimer) {
            clearInterval(this._answerTimer);
            this._answerTimer = undefined;
        }
    }

    disconnectedCallback() {
        this.stopAnswerTimer();
    }

    // ---------------- candidate 360 ----------------

    async open360(event) {
        const id = event.currentTarget.dataset.id;
        this.showProfile = true;
        this.profileLoading = true;
        this.profile = undefined;
        try {
            const p = await candidate360({ accountId: id });
            this.profile = {
                ...p,
                url: `/${p.id}`,
                initials: this.initials(p.name),
                experienceText: p.experience !== undefined && p.experience !== null ? `${p.experience} yrs experience` : '',
                facts: [p.designation, p.organization, p.location].filter((x) => x).join(' · '),
                sections: p.sections.map((s) => ({
                    ...s,
                    hasItems: s.items.length > 0,
                    items: s.items.map((it) => ({
                        ...it,
                        url: s.title === 'Files' ? `/lightning/r/ContentDocument/${it.id}/view` : `/${it.id}`
                    }))
                }))
            };
        } catch (e) {
            this.profile = { error: this.errorText(e), sections: [] };
        } finally {
            this.profileLoading = false;
        }
    }
    close360() {
        this.showProfile = false;
    }

    // ---------------- utils ----------------

    initials(name) {
        return (name || '?')
            .split(' ')
            .filter((w) => w)
            .slice(0, 2)
            .map((w) => w[0].toUpperCase())
            .join('');
    }

    errorText(e) {
        if (e && e.body) {
            if (Array.isArray(e.body)) {
                return e.body.map((b) => b.message).join(', ');
            }
            if (e.body.message) {
                return e.body.message;
            }
        }
        return (e && e.message) || 'Something went wrong. Please try again.';
    }
}