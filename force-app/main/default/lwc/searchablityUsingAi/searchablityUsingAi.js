import { LightningElement } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import search from '@salesforce/apex/CandidateSearchController.search';
import summarize from '@salesforce/apex/CandidateSearchController.summarize';
import candidate360 from '@salesforce/apex/CandidateSearchController.candidate360';
import plan from '@salesforce/apex/DataAskService.plan';
import ask from '@salesforce/apex/DataAskService.ask';

const PAGE_SIZE = 10;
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
        return !!(this.dataAnswer && this.dataAnswer.listViewApiName);
    }
    get listViewButton() {
        return this.dataAnswer ? 'Open list view: ' + this.dataAnswer.listViewLabel : '';
    }
    get listViewHint() {
        if (!this.dataAnswer || this.dataAnswer.listViewExact) {
            return '';
        }
        return 'No list view has this exact filter yet, so this opens "' + this.dataAnswer.listViewLabel + '". Use its filter panel to narrow it.';
    }
    handleOpenListView() {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: this.dataAnswer.objectApiName, actionName: 'list' },
            state: { filterName: this.dataAnswer.listViewApiName }
        });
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
        this.lastQuery = q;
        this.isLoading = true;
        this.loadingText = 'Understanding your question...';
        this.errorMessage = '';
        this.chatReply = '';
        this.unclearText = '';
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
            if (p.kind === 'unclear') {
                // 16-12-2026: no guess - the user says whether it is people or records
                this.unclearText = p.understood;
                this.routeText = '';
                this.mode = undefined;
                this.searched = false;
                return;
            }
            if (p.kind === 'data') {
                this.loadingText = p.understood ? p.understood + ' Searching...' : 'Searching your records...';
                try {
                    this.dataAnswer = await ask({ question: q });
                    this.mode = 'data';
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
            this.searched = true;
        } catch (e) {
            this.errorMessage = this.errorText(e);
            this.searched = true;
        } finally {
            this.isLoading = false;
        }
    }

    // 16-12-2026: the answer to the "people or records?" question
    async handleUnclearPeople() {
        await this.runChosen(() => this.peopleSearch(this.lastQuery, []));
    }
    async handleUnclearRecords() {
        await this.runChosen(async () => {
            this.loadingText = 'Searching your records...';
            this.dataAnswer = await ask({ question: this.lastQuery });
            this.mode = 'data';
        });
    }
    async runChosen(work) {
        this.unclearText = '';
        this.errorMessage = '';
        this.isLoading = true;
        try {
            await work();
        } catch (e) {
            this.errorMessage = this.errorText(e);
        } finally {
            this.searched = true;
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