import { LightningElement, wire } from 'lwc';
import { NavigationMixin, CurrentPageReference } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { loadStyle } from 'lightning/platformResourceLoader';
import { encodeDefaultFieldValues } from 'lightning/pageReferenceUtils';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import USER_ID from '@salesforce/user/Id';
import FORM_FACTOR from '@salesforce/client/formFactor';
import FIRST_NAME from '@salesforce/schema/User.FirstName';
import THEME from '@salesforce/resourceUrl/candidateMatchingTheme';
// 14-12-2026 Anantha: Email intake and WhatsApp setup inside this tab, only for users who may change them
import CAN_INTAKE from '@salesforce/customPermission/Manage_Intake_Configuration';
import CAN_WHATSAPP from '@salesforce/customPermission/Manage_WhatsApp_Configuration';
import getOverview from '@salesforce/apex/CandidateMatchingController.getOverview';
import getJobs from '@salesforce/apex/CandidateMatchingController.getJobs';
import getPresented from '@salesforce/apex/CandidateMatchingController.getPresented';
import getInterviews from '@salesforce/apex/CandidateMatchingController.getInterviews';
import getMatches from '@salesforce/apex/MatchCenterController.getMatches';
import getAutomation from '@salesforce/apex/MatchCenterController.getAutomation';
import getFeed from '@salesforce/apex/CandidateMatchingController.getFeed';
import getLinkedInRows from '@salesforce/apex/CmLinkedInCheckController.getRows';
import scoreNow from '@salesforce/apex/CmLinkedInCheckController.scoreNow';
import postUpdate from '@salesforce/apex/CandidateMatchingController.postUpdate';
import searchAll from '@salesforce/apex/CmSearchController.search';
import jobCounts from '@salesforce/apex/CmSowController.jobCounts';
import recordKind from '@salesforce/apex/CmWorkspaceController.recordKind';

const STORE = 'qbay.candidateMatching.';
const NAV = [
    { key: 'overview', label: 'Overview', icon: 'utility:home', group: '',
      tip: 'Your day at a glance: where your jobs are, client replies, interviews and LinkedIn proof.', from: 'Start here' },
    { key: 'intake', label: 'Upload & inbox', icon: 'utility:upload', group: 'Bring in',
      tip: 'Upload resumes and job descriptions (files or pasted text, auto-detect), and below it the intake inbox: everything received by upload, email and WhatsApp.', from: 'Same as Qbay Home › Upload Resume or JD' },
    { key: 'jobs', label: 'Jobs', icon: 'utility:case', group: 'Work the jobs',
      tip: 'Open any job (JD): ranked candidates by score first, then lineup, interviews, details, files and activity. Jobs on hold are under the On hold filter.', from: 'The Opportunity record page, in one place' },
    { key: 'lineups', label: 'Client lineups', icon: 'utility:groups', group: 'Work the jobs',
      tip: 'Everyone presented to clients, their decisions, and jobs ready for a lineup.', from: 'Presented Candidates across jobs' },
    { key: 'interviews', label: 'Interview schedule', icon: 'utility:event', group: 'Work the jobs',
      tip: 'Every interview booked on your open jobs - the past 30 days and the next 60 days - so you can see who is meeting whom and when.', from: 'Interview records' },
    { key: 'leads', label: 'Leads', icon: 'utility:adduser', group: 'Sell',
      tip: 'Your leads: list views, new lead, edit and Convert (account, contact and job opportunity).', from: 'Lead records' },
    { key: 'accounts', label: 'Accounts', icon: 'utility:company', group: 'Sell',
      tip: 'Candidates, clients, partners, vendors and more, by their existing record types.', from: 'Account records' },
    { key: 'opps', label: 'Opportunities', icon: 'utility:moneybag', group: 'Sell',
      tip: 'Resourcing, SW Sales and Project opportunities as a stage board or a table.', from: 'Opportunity records' },
    { key: 'tasks', label: 'Tasks & events', icon: 'utility:task', group: 'Engage',
      tip: 'My open, overdue and this week\'s tasks and events; new task, log a call, new event.', from: 'Same as My Tasks' },
    { key: 'email', label: 'Email', icon: 'utility:email', group: 'Engage',
      tip: 'Write to candidates (same composer as the candidate page) and client contacts, and see every email and WhatsApp sent.', from: 'Candidate Communication records' },
    { key: 'chatter', label: 'Chatter', icon: 'utility:chat', group: 'Engage',
      tip: 'Team posts on accounts and opportunities; post with an @mention.', from: 'Chatter on Account and Opportunity' },
    { key: 'search', label: 'Magic Search', icon: 'utility:search', group: 'Find',
      tip: 'Find people by skills, or ask any question about your records.', from: 'Same as Qbay Home › Magic Search' },
    { key: 'linkedin', label: 'LinkedIn check', icon: 'utility:check', group: 'Find',
      tip: 'Fetch LinkedIn profiles and see whether LinkedIn backs up the resume, per job.', from: 'The Fetch LinkedIn card and LinkedIn scores' },
    { key: 'pool', label: 'Talent pool', icon: 'utility:people', group: 'Find',
      tip: 'Every candidate with a 50+ match: their best job, score and LinkedIn check.', from: 'Job Match records' },
    { key: 'auto', label: 'Automations', icon: 'utility:settings', group: 'System',
      tip: 'Scoring and AI status. Read-only.', from: 'Same numbers as Match Center' },
    // 14-12-2026 Anantha: the two settings panels, shown only to users with their permission (see SETUP_ACCESS)
    { key: 'emailsetup', label: 'Email intake setup', icon: 'utility:email', group: 'System',
      tip: 'Settings for resumes and JDs received by email: mailbox, replies, update rules and jobs.', from: 'Same as the Intake Configuration tab' },
    { key: 'wasetup', label: 'WhatsApp setup', icon: 'utility:chat', group: 'System',
      tip: 'Settings for resumes and JDs received on WhatsApp: account, templates and replies.', from: 'Same as the WhatsApp Configuration tab' }
];
// old page keys still open the right place (stored page, deep links)
// CM-M1: bottom bar on phones ('more' opens the full menu)
const BOTTOM_BAR = [
    { key: 'overview', label: 'Overview', icon: 'utility:home' },
    { key: 'jobs', label: 'Jobs', icon: 'utility:case' },
    { key: 'intake', label: 'Upload', icon: 'utility:upload' },
    { key: 'search', label: 'Search', icon: 'utility:search' },
    { key: 'more', label: 'More', icon: 'utility:rows' }
];
// CM-M2: the floating + Create button on phones
const CREATE_ITEMS = [
    { key: 'upload', label: 'Upload resume or JD', icon: 'utility:upload', page: 'intake' },
    { key: 'lead', label: 'New lead', icon: 'standard:lead', object: 'Lead' },
    { key: 'account', label: 'New account', icon: 'standard:account', object: 'Account' },
    { key: 'opp', label: 'New opportunity', icon: 'standard:opportunity', object: 'Opportunity' },
    { key: 'task', label: 'New task', icon: 'standard:task', object: 'Task' },
    { key: 'interview', label: 'Book interview', icon: 'standard:event', object: 'Interview__c' }
];
// CM-Q1 / CM-Q2 (08-12-2026): the Qbay Home row inside this tab, doing what Qbay Home does.
// Feed shows IT Admin's My Tasks (myTasks) unchanged; Opportunities opens our Opportunities view (CM-Q2c);
// Mktg. Email (CM-Q2b) opens our Email view - Global.SendEmail without a record spins forever.
const QUICK_ROW = [
    { key: 'homefeed', label: 'Feed', icon: 'utility:feed', tip: 'My open tasks - the same list as Tasks & events › My open (CM-TC-004)' },
    { key: 'opps', label: 'Opportunities', icon: 'utility:opportunity', tip: 'Opportunities as a stage board or a table, new and edit (CM-Q2c)' },
    { key: 'mktgemail', label: 'Mktg. Email', icon: 'utility:email', tip: 'Write an email to a candidate or client contact (iBRAVE Connect composer)' }
];
// CM-Q2: places opened only from the quick row (not in the side menu)
const HOME_PAGES = [
    { key: 'homefeed', label: 'Feed' }
];
// 10-12-2026 standard first: Accounts and Opportunities open the standard tabs, so they are not pages of this tab
const STANDARD_LISTS = {}; // 10-12-2026 evening: none - Leads, Accounts and Opportunities stay inside this tab
// 14-12-2026 Anantha: setup pages need the same permission their panels need to save (IntakeConfigController / WhatsAppConfigController.canEdit)
const SETUP_ACCESS = { emailsetup: () => !!CAN_INTAKE, wasetup: () => !!(CAN_WHATSAPP || CAN_INTAKE) };
const allowed = (k) => !SETUP_ACCESS[k] || SETUP_ACCESS[k]();
const known = (k) => ((NAV.some((n) => n.key === k) && !STANDARD_LISTS[k]) || HOME_PAGES.some((n) => n.key === k)) && allowed(k);
// CM-F9: 'service' (Service requests view, removed 08-12-2026) opens Upload & inbox
// CM-Q2c / 10-12-2026: Opportunities (quick row and side menu) open the standard Opportunities list
// CM-TC-004 (09-12-2026): 'homefeed' (IT Admin's myTasks, which lists every user's open tasks) opens Tasks & events, so Feed and My open agree
const ALIAS = { drop: 'intake', inbox: 'intake', service: 'intake', homeopps: 'opps', homefeed: 'tasks' };
const canon = (k) => ALIAS[k] || k;
// menu places whose screen inside this tab comes in a later update (the card links to the standard list)
const PLANNED = {};


// 10-12-2026 (evening): Srimathi - keep the Candidate Matching screens for Leads, Accounts and Opportunities and add the extras
// CM-03: leads
// CM-LD: Lead has no record types, so the pills are its Status values (with counts); Mine / Team is the header switch
const LEAD_TABS = [
    { key: 'all', label: 'All', rts: [], note: 'every lead, newest first' },
    { key: 'new', label: 'New', rts: [], filter: 'open', criteria: { Status: 'New' } },
    { key: 'working', label: 'Working', rts: [], filter: 'open', criteria: { Status: 'Working' } },
    { key: 'nurturing', label: 'Nurturing', rts: [], filter: 'open', criteria: { Status: 'Nurturing' } },
    { key: 'qualified', label: 'Qualified (converted)', rts: [], filter: 'converted', note: 'converted to an account, contact and job' },
    { key: 'unqualified', label: 'Unqualified', rts: [], filter: 'open', criteria: { Status: 'Unqualified' } }
];
const LEAD_VIEWS = [];
// views where the header Mine / Team switch changes what is shown, and its label there
const SCOPE_JOB_VIEWS = ['overview', 'jobs', 'lineups', 'interviews'];
const SCOPE_RECORD_VIEWS = ['leads'];
// CM-SR: views with the header filter box (Jobs and the record / Engage screens have their own search)
const SEARCH_VIEWS = ['overview', 'intake', 'lineups', 'interviews', 'linkedin', 'pool', 'auto'];
const LEAD_COLS = [
    { label: 'Name', field: 'Name' },
    { label: 'Company', field: 'Company', editable: true },
    { label: 'Title', field: 'Title', editable: true },
    { label: 'Email', field: 'Email', type: 'email', editable: true },
    { label: 'Phone', field: 'Phone', type: 'phone', editable: true },
    { label: 'Status', field: 'Status' },
    { label: 'Source', field: 'LeadSource' },
    { label: 'Owner', field: 'Owner.Name' },
    { label: 'Created', field: 'CreatedDate', type: 'date' }
];
const LEAD_ACTIONS = [{ label: 'Convert', name: 'convert' }];

// CM-02: Accounts and Opportunities by their EXISTING record types (no new record types)
const ACCOUNT_COLS = [
    { label: 'Name', field: 'Name' },
    { label: 'Type', field: 'RecordType.Name' },
    { label: 'Industry', field: 'Industry' },
    { label: 'Phone', field: 'Phone', type: 'phone', editable: true },
    { label: 'Website', field: 'Website', type: 'url', editable: true },
    { label: 'Owner', field: 'Owner.Name' },
    { label: 'Last modified', field: 'LastModifiedDate', type: 'date' }
];
const ACCOUNT_TABS = [
    { key: 'cand', label: 'Candidates', rts: ['Candidates'], columns: [
        { label: 'Name', field: 'Name' },
        { label: 'Designation', field: 'Designation__c', editable: true },
        { label: 'Experience', field: 'Years_of_Experience__c' },
        { label: 'Location', field: 'Current_Location__c', editable: true },
        { label: 'Notice', field: 'Notice_Period__c', editable: true },
        { label: 'Phone', field: 'Phone', type: 'phone', editable: true },
        { label: 'Status', field: 'Status__c' },
        { label: 'Last modified', field: 'LastModifiedDate', type: 'date' }
    ] },
    { key: 'clients', label: 'Clients', rts: ['Direct_Customers', 'Indirect_Customers'], note: 'Direct and Indirect Customers' },
    { key: 'partners', label: 'Partners', rts: ['Channel_Partners', 'Recruiting_Partner', 'Delivery_Partners'], note: 'Channel, Recruiting and Delivery Partners' },
    { key: 'vendors', label: 'Vendors', rts: ['OSW_Original_Software_Vendors'], note: 'OSW - Original Software Vendors' },
    { key: 'people', label: 'Employees & contractors', rts: ['Employee', 'Contractor'], readOnly: true, note: 'managed in iBrave HRMS - view only here', columns: [
        { label: 'Name', field: 'Name' },
        { label: 'Type', field: 'RecordType.Name' },
        { label: 'Employee ID', field: 'Employee_ID__c' },
        { label: 'Designation', field: 'Designation__c' },
        { label: 'Email', field: 'Employee_Email__c', type: 'email' },
        { label: 'Joined', field: 'Date_of_Joining__c', type: 'date-local' }
    ] },
    { key: 'business', label: 'Business', rts: ['Business_Account'] }
];
const OPP_COLS = [
    { label: 'Name', field: 'Name' },
    { label: 'Account', field: 'Account.Name' },
    { label: 'Type', field: 'RecordType.Name' },
    { label: 'Stage', field: 'StageName' },
    { label: 'Close date', field: 'CloseDate', type: 'date-local', editable: true },
    { label: 'Amount', field: 'Amount', type: 'currency', editable: true },
    { label: 'On hold', field: 'Is_On_Hold__c', type: 'boolean' },
    { label: 'Owner', field: 'Owner.Name' }
];
const OPP_TABS = [
    { key: 'all', label: 'All', rts: [], note: 'every record type, newest first' },
    { key: 'res', label: 'Resourcing', rts: ['Resourcing'], filter: 'open', board: true, note: 'open · click a row for Job 360' },
    { key: 'sw', label: 'SW Sales', rts: ['SW_Sales'], filter: 'open', board: true, note: 'open' },
    { key: 'proj', label: 'Project', rts: ['Project'], filter: 'open', board: true, note: 'open' },
    { key: 'won', label: 'Won', rts: [], filter: 'won' },
    { key: 'hold', label: 'On hold', rts: [], filter: 'hold' }
];
const JOB_RTS = ['Resourcing'];
const LI_MAX = 50;
const LI_GROUPS = [
    { key: 'all', label: 'All' },
    { key: 'notfetched', label: 'Not fetched' },
    { key: 'todo', label: 'To check' },
    { key: 'Consistent', label: 'Consistent' },
    { key: 'LinkedIn stronger', label: 'LinkedIn stronger' },
    { key: 'Resume overstated', label: 'Resume overstated' },
    { key: 'Mismatch', label: 'Mismatch' }
];
const JOB_FILTERS = [
    { key: 'all', label: 'All' },
    { key: 'hold', label: 'On hold' },
    { key: 'nostrong', label: 'No 70+ match' },
    { key: 'notpresented', label: 'Nobody presented' }
];

const PAGE = 50; // CM-360: long lists render 50 rows at a time
const FRAME_MIN = 300; // px: the smallest frame; below this the page may scroll
const FIRST = { jobs: PAGE, li: PAGE, pool: PAGE, feed: 30, presented: PAGE, interviews: PAGE };
const URL_KEYS = ['c__view', 'c__job', 'c__cand', 'c__full', 'c__rec', 'c__lv', 'c__rt', 'c__new'];

/** CM-M1: a phone - the Salesforce mobile app on a phone, or any window narrower than 768px. */
function isPhoneNow() {
    try {
        return FORM_FACTOR === 'Small' || (typeof window !== 'undefined' && window.innerWidth < 768);
    } catch (e) {
        return false;
    }
}
/** CM-F7: case-insensitive match on any text in the row, one level into lists and nested objects (owner, fits...). */
function rowHas(row, term) {
    if (!term) return true;
    const test = (v, depth) => {
        if (v === null || v === undefined) return false;
        if (typeof v === 'string') return v.toLowerCase().includes(term);
        if (typeof v === 'number') return String(v) === term;
        if (depth > 1) return false;
        if (Array.isArray(v)) return v.some((x) => test(x, depth + 1));
        if (typeof v === 'object') return Object.keys(v).some((k) => test(v[k], depth + 1));
        return false;
    };
    return Object.keys(row || {}).some((k) => test(row[k], 0));
}
function errorText(e) {
    if (!e) return 'Unknown error';
    if (e.body && e.body.message) return e.body.message;
    return e.message || String(e);
}
function fmtDate(v) {
    if (!v) return '';
    return new Date(v).toLocaleDateString('en-IN', { day: '2-digit', month: 'short' });
}
function fmtDateTime(v) {
    if (!v) return 'Not scheduled';
    return new Date(v).toLocaleString('en-IN', { day: '2-digit', month: 'short', hour: '2-digit', minute: '2-digit' });
}
function num(v) {
    return v === null || v === undefined ? '—' : String(Math.round(v));
}
function tone(s) {
    if (!s) return 'cm-pill';
    if (s === 'Presented' || s === 'Resume overstated') return 'cm-pill tone-wait';
    if (['Selected', 'Joined', 'Client Interview Scheduled', 'Client Interview Completed', 'Consistent', 'LinkedIn stronger'].includes(s)) return 'cm-pill tone-good';
    if (['Rejected', 'Withdrawn', 'Screening Rejected', 'Mismatch'].includes(s)) return 'cm-pill tone-bad';
    return 'cm-pill';
}
function safeGet(k, d) {
    try {
        const v = window.localStorage.getItem(STORE + k);
        return v === null ? d : v;
    } catch (e) {
        return d;
    }
}
function safeSet(k, v) {
    try {
        window.localStorage.setItem(STORE + k, v);
    } catch (e) {
        // storage blocked: keep defaults
    }
}

/**
 * Candidate Matching tab (03-12-2026). A separate tab beside Match Center. White at rest, teal on hover.
 * Reuses the Qbay Home uploader, intake inbox and Magic Search, the Opportunity page components and the
 * LinkedIn Fetch card unchanged; their colours follow this tab's theme through the candidateMatchingTheme
 * stylesheet, which only applies inside .cm-app.
 */
export default class CandidateMatching extends NavigationMixin(LightningElement) {
    page = canon(safeGet('page', 'overview'));
    wide = safeGet('wide', '0') === '1';
    mine = safeGet('mine', '0') === '1';
    loading = false;
    viewSearch = '';
    phone = isPhoneNow(); // CM-M1: phone layout (Salesforce app on a phone, or a window under 768px)
    menuOpen = false;
    createOpen = false; // CM-M2
    counts; // CM-F10: { mine, team } open jobs
    searchHits; // CM-F7: org-wide results for the Overview filter

    overview;
    jobs;
    presented;
    interviews;
    matchRows;
    automation;

    feed;

    jobId;
    jobTab = 'matches';
    jobFilter = 'all';
    jobStage;
    jobSearch = '';
    liGroup = 'all';
    liCheck;
    liSelected = [];
    liConfirmIds;
    liScoring = false;
    fetchFor;
    profileId;
    postJobId;
    postText = '';
    posting = false;

    tip = { on: false, title: '', text: '', from: '', style: '' };

    // CM-360: full view, back stack and deep links
    jobFull = false;
    jobPickCandidate; // 22-12-2026 (CM-C360-018): candidate to tick when the job opens on its lineup
    extraJob; // a job opened from Candidate 360 that is not in the open-jobs list (closed, or another owner's)
    backCandidate; // { id, name } - the Candidate 360 that opened the current job
    profileFromJob; // job name shown as "Back to ..." in Candidate 360 when it was opened from a job
    limits = { ...FIRST };
    lastLoaded;
    pageRef;
    // 17-12-2026: what the record screens open on, from a Magic Search link (c__lv, c__rt, c__new)
    wsOpen;

    @wire(getRecord, { recordId: USER_ID, fields: [FIRST_NAME] })
    user;

    /** Deep link: c__view, c__job, c__cand, c__full in the URL, so refresh and browser Back keep the place. */
    @wire(CurrentPageReference)
    setPageRef(ref) {
        this.pageRef = ref;
        const st = (ref && ref.state) || {};
        // 10-12-2026 L2: leads ticked on the standard Leads list, to convert here
        if (st.c__leads && st.c__leads !== this._leadsParam) {
            this._leadsParam = st.c__leads;
            this.startConvert(String(st.c__leads).split(','));
        }
        const view = canon(st.c__view);
        if (!view || !known(view)) return;
        // 17-12-2026: links from Magic Search - open the Accounts / Opportunities / Leads screen on a record type tab,
        // an org list view or the New form; the keys are then taken out of the URL so Refresh does not repeat them
        if (st.c__lv || st.c__rt || st.c__new) {
            this.wsOpen = { orgView: st.c__lv || '', rt: st.c__rt || '', create: st.c__new === '1', nonce: Date.now() };
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            window.setTimeout(() => this.syncUrl(), 0);
        }
        let reload = false;
        if (view !== this.page) {
            this.page = view;
            safeSet('page', this.page);
            reload = true;
        }
        if (st.c__job && st.c__job !== this.jobId) {
            this.jobId = st.c__job;
            reload = true;
        }
        const cand = st.c__cand || undefined;
        if (cand !== this.profileId) this.profileId = cand;
        const full = st.c__full === '1';
        if (full !== this.jobFull) this.jobFull = full;
        // CM-NAV: c__rec = the record whose details panel is open (Back closes it, Refresh keeps it)
        const rec = st.c__rec || undefined;
        if (rec !== this.recId) {
            if (rec) this.openRecordInTab(rec);
            else this.clearOpenRecord();
        }
        if (reload && this._started) this.loadPage();
    }
    syncUrl() {
        const ref = this.pageRef;
        if (!ref || !ref.attributes) return;
        const state = {};
        Object.keys(ref.state || {}).forEach((k) => {
            if (!URL_KEYS.includes(k)) state[k] = ref.state[k];
        });
        state.c__view = this.page;
        if (this.page === 'jobs' && this.jobId) state.c__job = this.jobId;
        if (this.page === 'jobs' && this.jobFull) state.c__full = '1';
        if (this.profileId) state.c__cand = this.profileId;
        if (this.recId) state.c__rec = this.recId;
        const now = ref.state || {};
        if (URL_KEYS.every((k) => (now[k] || '') === (state[k] || ''))) return;
        this[NavigationMixin.Navigate]({ type: ref.type, attributes: ref.attributes, state });
    }

    connectedCallback() {
        loadStyle(this, THEME).catch(() => {
            // the tab still works with the components' own colours
        });
        if (!known(this.page)) this.page = 'overview';
        this._onResize = () => {
            window.clearTimeout(this._resizeTimer);
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            this._resizeTimer = window.setTimeout(() => this.fitToWindow(), 150);
        };
        window.addEventListener('resize', this._onResize);
        // 14-12-2026: if anything still makes the Lightning page scroll (utility bar, banners loading late), fit again
        this._onPageScroll = () => {
            if ((window.scrollY || 0) > 0 && !this.phone) {
                window.clearTimeout(this._resizeTimer);
                // eslint-disable-next-line @lwc/lwc/no-async-operation
                this._resizeTimer = window.setTimeout(() => this.fitToWindow(), 100);
            }
        };
        window.addEventListener('scroll', this._onPageScroll, { passive: true });
        this._started = true;
        // CM-NAV: links inside the tab (inbox chips and others) ask the page to open a record here
        this._onOpenRecord = (e) => this.handleOpenRecord(e);
        this.template.addEventListener('openrecord', this._onOpenRecord);
        this.loadPage();
        this.loadCounts(true);
    }
    // Fix 5 (14-12-2026): if a section inside this page crashes, show a message with Reload instead of a blank page
    childError;
    errorCallback(error, stack) {
        this.childError = (error && error.message) || 'Unknown error';
        // eslint-disable-next-line no-console
        console.error('Candidate Matching section error', error, stack);
    }
    get hasChildError() {
        return !!this.childError;
    }
    handleReloadAfterError() {
        this.childError = undefined;
        window.location.reload();
    }
    disconnectedCallback() {
        window.removeEventListener('resize', this._onResize);
        window.removeEventListener('scroll', this._onPageScroll);
        if (this._onOpenRecord) this.template.removeEventListener('openrecord', this._onOpenRecord);
        window.clearTimeout(this._resizeTimer);
    }
    renderedCallback() {
        if (!this._fitted) {
            this._fitted = true;
            this.refit();
        }
    }

    // ------------------------------------------------------------------ shell

    /**
     * CM-UI: the tab fills the window from where it starts down to the bottom edge, so the Lightning page itself
     * never scrolls. Inside, the panel, the page body (or the job list and job pane) each scroll on their own.
     */
    appHeight = 0;
    fitToWindow() {
        this.phone = isPhoneNow();
        if (this.phone) {
            this.appHeight = 0; // CM-M1: on a phone the page scrolls normally
            return;
        }
        const el = this.template.querySelector('.cm-app');
        if (!el) return;
        const top = el.getBoundingClientRect().top + (window.scrollY || 0);
        // CM-F8: no 480px floor any more - on a 1366x768 screen that was taller than the space, so the whole page scrolled
        const h = Math.max(FRAME_MIN, Math.floor(window.innerHeight - top - 12));
        if (Math.abs(h - this.appHeight) > 1) this.appHeight = h;
        // whatever Lightning adds below the tab (padding, footer) is taken off too, so the page never scrolls
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        window.requestAnimationFrame(() => {
            // 14-12-2026: also count the Q Sales utility bar strip at the bottom (added 10-12), which loads after the
            // tab and pushed the Lightning page 1-2 cm taller than the window, so an outer page scrollbar appeared
            const page = document.scrollingElement || document.documentElement;
            const full = Math.max(page ? page.scrollHeight : 0, document.body ? document.body.scrollHeight : 0);
            const over = full - window.innerHeight;
            if (over > 0 && this.appHeight - over >= FRAME_MIN) {
                this.appHeight = this.appHeight - over;
                window.scrollTo(0, 0);
            }
        });
    }
    /** CM-F8: the Lightning header can settle after the first paint (app nav, banners) - measure again shortly after. */
    refit() {
        this.fitToWindow();
        [400, 1500, 3000, 6000].forEach((ms) => {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            window.setTimeout(() => this.fitToWindow(), ms);
        });
    }
    get appStyle() {
        return this.appHeight ? 'height:' + this.appHeight + 'px;' : '';
    }
    get bodyClass() {
        // 17-12-2026: every record list screen (leads, accounts, opportunities, tasks, email, chatter) fills the page height like the standard list (is-fill)
        const fill = ['leads', 'accounts', 'opps', 'tasks', 'email', 'chatter'].includes(this.page);
        return 'cm-body' + (this.page === 'jobs' ? ' is-split' : '') + (fill ? ' is-fill' : '');
    }
    get appClass() {
        return 'cm-app' + (this.wide ? ' is-wide' : '') + (this.phone ? ' is-phone' : '') + (this.menuOpen ? ' is-menu-open' : '');
    }
    get navGroups() {
        const out = [];
        NAV.forEach((n) => {
            if (!allowed(n.key)) return; // 14-12-2026 Anantha: setup pages only for users with the permission
            let g = out.find((x) => x.name === n.group);
            if (!g) {
                g = { name: n.group, key: 'g-' + (n.group || 'top'), hasName: !!n.group, items: [] };
                out.push(g);
            }
            g.items.push({
                ...n,
                cls: 'cm-nav' + (n.key === this.page ? ' is-on' : ''),
                current: n.key === this.page ? 'page' : null,
                badge: this.badgeFor(n.key)
            });
        });
        return out;
    }
    badgeFor(key) {
        const o = this.overview;
        if (!o) return null;
        if (key === 'lineups' && o.awaitingClient) return o.awaitingClient;
        if (key === 'linkedin' && o.linkedInToCheck) return o.linkedInToCheck;
        return null;
    }
    get expandLabel() {
        return this.wide ? 'Collapse menu' : 'Expand menu';
    }
    get collapseGlyph() {
        return this.wide ? '«' : '»';
    }
    get wideText() {
        return this.wide ? 'true' : 'false';
    }
    get expandIcon() {
        return this.wide ? 'utility:chevronleft' : 'utility:chevronright';
    }
    toggleWide() {
        this.wide = !this.wide;
        safeSet('wide', this.wide ? '1' : '0');
        this.hideTip();
    }
    get pageLabel() {
        const n = NAV.find((x) => x.key === this.page) || HOME_PAGES.find((x) => x.key === this.page);
        return n ? n.label : '';
    }
    get scopeMineCls() {
        return this.mine ? 'is-on' : '';
    }
    get scopeTeamCls() {
        return this.mine ? '' : 'is-on';
    }
    setMine() {
        this.setScope(true);
    }
    setTeam() {
        this.setScope(false);
    }
    setScope(mine, remember = true) {
        if (this.mine === mine) return;
        this.mine = mine;
        if (remember) safeSet('mine', mine ? '1' : '0');
        this.overview = undefined;
        this.jobs = undefined;
        this.presented = undefined;
        this.interviews = undefined;
        this.feed = undefined;
        this.loadPage();
    }
    handleNav(event) {
        this.menuOpen = false;
        const k = event.currentTarget.dataset.key;
        if (STANDARD_LISTS[k]) {
            // 10-12-2026 standard first: the full standard list with every standard feature
            this[NavigationMixin.Navigate]({ type: 'standard__objectPage', attributes: { objectApiName: STANDARD_LISTS[k], actionName: 'list' }, state: { filterName: 'Recent' } });
            return;
        }
        this.go(k);
    }
    go(target, extra) {
        const page = canon(target);
        if (page !== this.page) {
            this.limits = { ...FIRST };
            this.viewSearch = '';
        }
        this.page = page;
        safeSet('page', page);
        if (page !== 'jobs') {
            this.jobFull = false;
            this.backCandidate = undefined;
        }
        this.openRecId = undefined;
        this.openRecName = undefined;
        this.recordPanel = undefined;
        this.recId = undefined;
        if (extra) Object.assign(this, extra);
        this.hideTip();
        this.loadPage();
        this.syncUrl();
    }
    refreshAll() {
        this.overview = undefined;
        this.jobs = undefined;
        this.presented = undefined;
        this.interviews = undefined;
        this.matchRows = undefined;
        this.liCheck = undefined;
        this.automation = undefined;
        this.feed = undefined;
        this.loadPage();
        this.loadCounts(false);
        // CM-LD: one Refresh (this header) also reloads the record and Engage screens
        this.template.querySelectorAll('c-cm-record-workspace, c-cm-engage').forEach((c) => c.refresh());
    }
    get showScope() {
        return SCOPE_JOB_VIEWS.includes(this.page) || SCOPE_RECORD_VIEWS.includes(this.page);
    }
    get scopeMineLabel() {
        if (!SCOPE_JOB_VIEWS.includes(this.page)) return 'Mine';
        return this.counts ? 'My jobs (' + this.counts.mine + ')' : 'My jobs';
    }
    get scopeTeamLabel() {
        return SCOPE_JOB_VIEWS.includes(this.page) && this.counts ? 'Team (' + this.counts.team + ')' : 'Team';
    }
    /**
     * CM-F10: open-job counts for the switch. A recruiter who owns no open job lands on Team instead of an empty
     * page; that automatic switch is not saved, so their own choice is still remembered.
     */
    async loadCounts(autoSwitch) {
        try {
            this.counts = await jobCounts();
            this.countsError = undefined;
            if (autoSwitch && this.mine && this.counts.mine === 0 && this.counts.team > 0) this.setScope(false, false);
        } catch (e) {
            this.counts = undefined;
            this.countsError = errorText(e); // CM-MSG-4: shown next to the Mine / Team switch, with Retry
        }
    }
    feedError;
    countsError;
    retryFeed() {
        this.feed = undefined;
        this.feedError = undefined;
        this.loadPage();
    }
    retryCounts() {
        this.countsError = undefined;
        this.loadCounts(false);
    }
    get countsErrorText() {
        return 'Could not load the job counts. ' + (this.countsError || '');
    }
    get ownerScope() {
        return this.mine ? 'mine' : 'team';
    }

    // hover card on the vertical panel: full name, what it is for, where it came from
    showTip(event) {
        if (this.phone) return; // CM-M1: no hover cards on touch screens
        const key = event.currentTarget.dataset.key;
        const n = NAV.find((x) => x.key === key);
        if (!n) return;
        const r = event.currentTarget.getBoundingClientRect();
        this.tip = { on: true, title: n.label, text: n.tip, from: n.from, style: 'top:' + Math.max(8, r.top - 4) + 'px;left:' + (r.right + 12) + 'px;' };
    }
    hideTip() {
        if (this.tip.on) this.tip = { ...this.tip, on: false };
    }
    get tipClass() {
        return 'cm-tip' + (this.tip.on ? ' is-on' : '');
    }

    get greeting() {
        const h = new Date().getHours();
        const part = h < 12 ? 'Good morning' : h < 17 ? 'Good afternoon' : 'Good evening';
        const name = this.user && this.user.data ? getFieldValue(this.user.data, FIRST_NAME) : '';
        return name ? part + ', ' + name : part;
    }
    get today() {
        return new Date().toLocaleDateString('en-IN', { weekday: 'long', day: 'numeric', month: 'long' });
    }

    // ------------------------------------------------------------------ loading

    get updatedText() {
        return this.lastLoaded ? 'Updated ' + new Date(this.lastLoaded).toLocaleTimeString('en-IN', { hour: '2-digit', minute: '2-digit' }) : '';
    }

    /** Each view's data is fetched once and kept until Refresh (or a change made here), not on every menu switch. */
    async loadPage() {
        const p = this.page;
        const mine = this.mine;
        this.loading = true;
        try {
            const tasks = [];
            if (!this.overview) tasks.push(getOverview({ mine }).then((o) => (this.overview = o)));
            if (['jobs', 'lineups', 'overview'].includes(p) && !this.jobs) tasks.push(getJobs({ mine }).then((j) => (this.jobs = j)));
            if (p === 'overview' && !this.feed) tasks.push(
                    getFeed({ mine })
                        .then((f) => {
                            this.feed = f;
                            this.feedError = undefined;
                        })
                        .catch((e) => {
                            // CM-MSG-4: say it failed (with Retry) instead of "No posts or activity"
                            this.feed = [];
                            this.feedError = errorText(e);
                        })
                );
            if ((p === 'lineups' || p === 'interviews') && !this.presented) tasks.push(getPresented({ mine }).then((x) => (this.presented = x)));
            if (p === 'interviews' && !this.interviews) tasks.push(getInterviews({ mine }).then((x) => (this.interviews = x)));
            if (p === 'linkedin' && !this.liCheck) tasks.push(getLinkedInRows().then((x) => (this.liCheck = x)));
            if (p === 'pool' && !this.matchRows) {
                tasks.push(getMatches({ contextId: null, jobId: null, filter: 'shortlist' }).then((x) => (this.matchRows = x)));
            }
            if (p === 'auto' && !this.automation) tasks.push(getAutomation().then((x) => (this.automation = x)));
            await Promise.all(tasks);
            if (tasks.length) this.lastLoaded = Date.now();
            // keep a deep-linked or 360-opened job even when it is not in the open-jobs list
            if (p === 'jobs' && this.jobs && this.jobs.length && !this.jobId) {
                // 22-12-2026 (CM-OVR-007): the first job of the list as filtered (e.g. a stage), none if it is empty
                const list = this.jobFilter === 'stage' ? this.jobFiltered : this.jobs;
                if (list.length) this.jobId = list[0].id;
            }
        } catch (e) {
            this.toast('Could not load', errorText(e), 'error');
        } finally {
            this.loading = false;
        }
    }

    // ------------------------------------------------------------------ page switches

    /** CM-Q2c: the ← button in the header goes back to Overview from any other place. */
    get showBack() {
        return this.page !== 'overview';
    }
    goOverview() {
        this.menuOpen = false;
        this.go('overview');
    }
    get isOverview() {
        return this.page === 'overview';
    }
    get isIntake() {
        return this.page === 'intake';
    }
    get isJobs() {
        return this.page === 'jobs';
    }
    get isLineups() {
        return this.page === 'lineups';
    }
    get isInterviews() {
        return this.page === 'interviews';
    }
    get isSearch() {
        return this.page === 'search';
    }
    get isLinkedIn() {
        return this.page === 'linkedin';
    }
    get isPool() {
        return this.page === 'pool';
    }
    get isAuto() {
        return this.page === 'auto';
    }
    // 14-12-2026 Anantha: Email intake and WhatsApp setup panels
    get isEmailSetup() {
        return this.page === 'emailsetup' && allowed('emailsetup');
    }
    get isWhatsAppSetup() {
        return this.page === 'wasetup' && allowed('wasetup');
    }
    get canEmailSetup() {
        return allowed('emailsetup');
    }
    get canWhatsAppSetup() {
        return allowed('wasetup');
    }
    openEmailSetup() {
        this.go('emailsetup');
    }
    openWhatsAppSetup() {
        this.go('wasetup');
    }
    // 10-12-2026 evening: Leads, Accounts and Opportunities screens kept inside this tab (with the extras)
    get isLeads() {
        return this.page === 'leads';
    }
    get leadTabs() {
        return LEAD_TABS;
    }
    get leadViews() {
        return LEAD_VIEWS;
    }
    get leadCols() {
        return LEAD_COLS;
    }
    get leadActions() {
        return LEAD_ACTIONS;
    }
    handleLeadAction(event) {
        const { action, row } = event.detail;
        if (action === 'convert') this.startConvert([row.Id]);
    }
    get isAccounts() {
        return this.page === 'accounts';
    }
    get isOpps() {
        return this.page === 'opps';
    }
    get accountTabs() {
        return ACCOUNT_TABS;
    }
    get accountCols() {
        return ACCOUNT_COLS;
    }
    get oppTabs() {
        return OPP_TABS;
    }
    get oppCols() {
        return OPP_COLS;
    }
    get jobRts() {
        return JOB_RTS;
    }
    /**
     * 10-12-2026 L2: Convert from the standard Leads list. The list button "Convert to candidate / client"
     * (Visualforce CmLeadConvertList) opens this tab with c__leads = the ticked lead ids; each one opens the
     * convert dialog in turn (account, contact and job opportunity, as before).
     */
    convertQueue = [];
    convertLeadId;
    lastConverted;
    convertedCount = 0;
    convertTotal = 0;
    convertPos = 0;
    startConvert(ids) {
        const list = (ids || []).filter((x) => /^00Q[a-zA-Z0-9]{12,15}$/.test(x));
        if (!list.length) return;
        this.lastConverted = undefined;
        this.convertedCount = 0;
        this.convertQueue = list.slice(1);
        this.convertTotal = list.length;
        this.convertPos = 1;
        this.convertLeadId = list[0];
    }
    nextConvert() {
        const next = this.convertQueue.length ? this.convertQueue[0] : undefined;
        this.convertQueue = this.convertQueue.slice(1);
        // close the dialog first, then open it again for the next lead (it loads its lead when it opens)
        this.convertLeadId = undefined;
        if (next) {
            this._nextLead = next;
            this.convertPos++;
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            window.setTimeout(() => {
                this.convertLeadId = this._nextLead;
            }, 0);
        } else {
            this.clearLeadsParam();
        }
    }
    closeConvert() {
        this.nextConvert();
    }
    leadConverted(event) {
        this.lastConverted = event.detail;
        this.convertedCount++;
        this.jobs = undefined;
        this.overview = undefined;
        const more = this.convertQueue.length > 0;
        this.nextConvert();
        if (!more) this.loadPage();
        const ws = this.template.querySelector('c-cm-record-workspace');
        if (ws) ws.refresh();
    }
    get convertProgress() {
        return this.convertTotal > 1 ? "Lead " + this.convertPos + " of " + this.convertTotal + " · " + this.convertedCount + " converted" : "";
    }
    /** drops c__leads from the URL so a refresh does not open the convert again */
    clearLeadsParam() {
        const ref = this.pageRef;
        if (!ref || !ref.state || !ref.state.c__leads) return;
        const state = { ...ref.state };
        delete state.c__leads;
        this[NavigationMixin.Navigate]({ type: ref.type, attributes: ref.attributes, state }, true);
    }
    backToLeads() {
        this[NavigationMixin.Navigate]({ type: 'standard__objectPage', attributes: { objectApiName: 'Lead', actionName: 'list' }, state: { filterName: 'Recent' } });
    }
    get convertedJobText() {
        const c = this.lastConverted;
        return c && c.opportunityId ? 'Lead converted. New job: ' + c.opportunityName : '';
    }
    openConvertedJob() {
        const c = this.lastConverted;
        if (!c || !c.opportunityId) return;
        this.lastConverted = undefined;
        this.openWorkspaceJob({ detail: { jobId: c.opportunityId, jobName: c.opportunityName } });
    }
    /** A Resourcing opportunity from a workspace opens its Job 360 here. */
    openWorkspaceJob(event) {
        const { jobId, jobName } = event.detail;
        if (!jobId) return;
        if (!(this.jobs || []).some((j) => j.id === jobId)) this.extraJob = { id: jobId, name: jobName };
        this.go('jobs', { jobId, jobTab: 'j360', jobFull: true, backCandidate: undefined, jobFilter: 'all', jobStage: undefined, jobSearch: '' });
    }
    /** Engage: tasks & events, email, Chatter (one cmEngage per page). */
    /** CM-Q2: Feed / Opportunities open IT Admin's Qbay Home views here.
     *  CM-Q2b: Mktg. Email opens our Email view (the standard Global.SendEmail action never loads without a record). */
    handleQuick(event) {
        if (event.currentTarget.dataset.key === 'mktgemail') {
            this.menuOpen = false;
            this.go('email');
            return;
        }
        this.handleNav(event);
    }
    get isHomeFeed() {
        return this.page === 'homefeed';
    }
    get quickRow() {
        return QUICK_ROW;
    }
    get isTasksPage() {
        return this.page === 'tasks';
    }
    get isEmailPage() {
        return this.page === 'email';
    }
    get isChatterPage() {
        return this.page === 'chatter';
    }
    /** Menu places whose own screen comes in a later update: a short card with a link to the standard list. */
    get isComing() {
        return PLANNED[this.page] !== undefined;
    }
    get comingObject() {
        return PLANNED[this.page] || '';
    }
    openObjectHome() {
        const objectApiName = PLANNED[this.page];
        if (!objectApiName) return;
        this[NavigationMixin.Navigate]({ type: 'standard__objectPage', attributes: { objectApiName, actionName: 'home' } });
    }

    // ------------------------------------------------------------------ overview

    get stats() {
        const o = this.overview;
        if (!o) return [];
        return [
            { key: 'jobs', label: 'Open jobs', value: o.openJobs, sub: o.positions + ' positions · ' + o.onHold + ' on hold', icon: 'utility:case' },
            { key: 'pool', label: 'People 50+', value: o.eligiblePeople, sub: o.strongPeople + ' strong (70+)', icon: 'utility:people' },
            { key: 'lineups', label: 'Presented', value: o.presented, sub: o.awaitingClient + ' waiting for the client', icon: 'utility:groups' },
            { key: 'interviews', label: 'Interviews', value: o.interviewsWeek, sub: 'next 7 days', icon: 'utility:event' },
            { key: 'linkedin', label: 'LinkedIn checked', value: o.linkedInChecked, sub: o.linkedInToCheck + ' still to check', icon: 'utility:check' }
        ];
    }
    openStat(event) {
        this.go(event.currentTarget.dataset.key);
    }
    get stageBars() {
        const o = this.overview;
        if (!o) return [];
        // CM-F7: with text in the filter box each bar counts only the jobs that match (owner, client, stage from the jobs list)
        const term = this.viewTerm;
        const full = new Map((this.jobs || []).map((j) => [j.id, j]));
        const stages = term
            ? o.stages.map((s) => {
                  const kept = (s.jobs || []).filter((j) => rowHas(j, term) || rowHas(full.get(j.id), term) || rowHas({ stage: s.label }, term));
                  return { ...s, jobs: kept, count: kept.length };
              })
            : o.stages;
        const max = Math.max(1, ...stages.map((s) => s.count));
        const n = stages.length;
        return stages.map((s, i) => {
            const jobs = (s.jobs || []).slice(0, 8).map((j) => ({
                ...j,
                bestText: num(j.best),
                meta: [j.client, j.eligible + ' at 50+', j.ageDays + ' d open', j.onHold ? 'on hold' : null].filter(Boolean).join(' · ')
            }));
            return {
                key: s.label,
                label: s.label,
                count: s.count,
                jobs,
                hasJobs: jobs.length > 0,
                more: (s.jobs || []).length > 8 ? (s.jobs.length - 8) + ' more' : '',
                cls: 'cm-stage' + (s.count ? '' : ' is-zero') + (i < 3 ? ' pop-right' : i >= n - 3 ? ' pop-left' : ''),
                style: 'height:' + Math.max(6, Math.round((s.count / max) * 64)) + 'px'
            };
        });
    }
    openStage(event) {
        const stage = event.currentTarget.dataset.stage;
        if (!stage) return;
        // 22-12-2026 (CM-OVR-007): show the first job of this stage, or none - never the job picked before
        const first = (this.jobs || []).find((j) => j.stage === stage);
        this.go('jobs', { jobFilter: 'stage', jobStage: stage, jobSearch: '', jobId: first ? first.id : undefined, jobFull: false, backCandidate: undefined });
    }
    openStageJob(event) {
        event.stopPropagation();
        this.go('jobs', { jobId: event.currentTarget.dataset.job, jobTab: 'matches', jobFilter: 'all', jobStage: undefined, jobSearch: '' });
    }
    get summaryLine() {
        const o = this.overview;
        if (!o) return '';
        const plural = (n, one, many) => n + ' ' + (n === 1 ? one : many);
        const bits = [plural(o.openJobs, 'open job', 'open jobs'), o.awaitingClient + ' waiting on clients', plural(o.interviewsWeek, 'interview', 'interviews') + ' this week'];
        if (o.jobsWithoutStrong) bits.push(plural(o.jobsWithoutStrong, 'job', 'jobs') + ' still without a 70+ match');
        return bits.join(' · ');
    }
    get attentionRows() {
        const icons = { nostrong: 'utility:warning', closing: 'utility:clock', noreply: 'utility:chat' };
        return this.overview ? (this.overview.attention || []).filter((a) => this.hit(a)).map((a) => ({ ...a, icon: icons[a.kind] || 'utility:info' })) : [];
    }
    get hasAttention() {
        return this.attentionRows.length > 0;
    }
    get weekStats() {
        const o = this.overview;
        if (!o) return [];
        return [
            { key: 'r', label: 'new candidates (7 days)', value: o.newResumes || 0 },
            { key: 's', label: 'new strong matches', value: o.newStrong || 0 },
            { key: 'c', label: 'still to check on LinkedIn', value: o.linkedInToCheck || 0 }
        ];
    }

    // ------------------------------------------------------------------ team feed

    get feedRows() {
        return this.feedAll.slice(0, this.limits.feed);
    }
    get feedMore() {
        return this.moreLabel(this.feedAll.length, 'feed');
    }
    get feedAll() {
        const icons = { post: 'utility:chat', presented: 'utility:groups', interview: 'utility:event', match: 'utility:target' };
        return (this.feed || []).filter((f) => this.hit(f)).map((f) => ({
            ...f,
            icon: icons[f.kind] || 'utility:feed',
            when: f.whenOn ? new Date(f.whenOn).toLocaleString('en-IN', { day: '2-digit', month: 'short', hour: '2-digit', minute: '2-digit' }) : '',
            hasJob: !!f.jobId,
            hasCandidate: !!f.candidateId
        }));
    }
    get hasFeed() {
        return this.feedRows.length > 0;
    }
    get postJobOptions() {
        return (this.jobs || []).map((j) => ({ label: j.name + (j.client ? ' · ' + j.client : ''), value: j.id }));
    }
    get postDisabled() {
        return this.posting || !this.postJobId || !(this.postText || '').trim();
    }
    handlePostJob(event) {
        this.postJobId = event.detail.value;
    }
    handlePostText(event) {
        this.postText = event.target.value;
    }
    async handlePost() {
        this.posting = true;
        try {
            await postUpdate({ parentId: this.postJobId, text: this.postText.trim() });
            this.postText = '';
            this.feed = await getFeed({ mine: this.mine });
            this.toast('Posted', 'Your update is on the job\'s Chatter feed.', 'success');
        } catch (e) {
            this.toast('Could not post', errorText(e), 'error');
        } finally {
            this.posting = false;
        }
    }
    openFeedJob(event) {
        this.go('jobs', { jobId: event.currentTarget.dataset.job, jobTab: 'matches', jobFilter: 'all', jobStage: undefined, jobSearch: '' });
    }

    // ------------------------------------------------------------------ candidate 360

    open360(event) {
        if (event && event.preventDefault) event.preventDefault();
        const id = event.detail && event.detail.candidateId ? event.detail.candidateId : event.currentTarget.dataset.id;
        if (id) {
            this.profileId = id;
            // opened from a job: Candidate 360 offers "Back to <job>"
            const job = this.page === 'jobs' ? this.selectedJob : undefined;
            this.profileFromJob = job ? job.name || 'the job' : undefined;
            this.syncUrl();
        }
        this.hideTip();
    }
    close360() {
        this.profileId = undefined;
        this.profileFromJob = undefined;
        this.syncUrl();
    }
    /** Candidate 360 > job: opens that job's Job 360 (full view), with a way back to the candidate. */
    from360Job(event) {
        const { jobId, tab, jobName, candidateName } = event.detail;
        const back = this.profileId ? { id: this.profileId, name: candidateName || 'candidate' } : undefined;
        // 22-12-2026 (CM-C360-018): the lineup opens with this candidate ticked
        this.jobPickCandidate = tab === 'lineup' ? this.profileId : undefined;
        this.profileId = undefined;
        this.profileFromJob = undefined;
        if (jobId && !(this.jobs || []).some((j) => j.id === jobId)) this.extraJob = { id: jobId, name: jobName };
        this.go('jobs', { jobId, jobTab: tab === 'lineup' ? 'lineup' : 'j360', jobFull: true, backCandidate: back, jobFilter: 'all', jobStage: undefined, jobSearch: '' });
    }
    backToCandidate() {
        const b = this.backCandidate;
        if (!b) return;
        this.backCandidate = undefined;
        this.profileId = b.id;
        this.profileFromJob = this.selectedJob ? this.selectedJob.name || 'the job' : undefined;
        this.syncUrl();
    }
    get backCandidateLabel() {
        return this.backCandidate ? '‹ Back to ' + this.backCandidate.name : '';
    }
    handleFullView(event) {
        this.jobFull = !!(event.detail && event.detail.full);
        if (!this.jobFull) this.backCandidate = undefined;
        this.syncUrl();
    }
    exitFull() {
        this.jobFull = false;
        this.backCandidate = undefined;
        this.syncUrl();
    }
    get jobsClass() {
        return 'cm-jobs' + (this.jobFull ? ' is-full' : '');
    }
    get selectedJobName() {
        const j = this.selectedJob;
        return j && j.name ? j.name : 'Job';
    }
    from360Fetch(event) {
        if (this.phone) {
            this.toast('Use a desktop', 'LinkedIn fetch needs the Qbay LinkedIn Fetch extension in Chrome on a computer.', 'info');
            return;
        }
        this.profileId = undefined;
        this.fetchFor = event.detail.candidateId;
    }
    get waitingRows() {
        return this.overview ? this.overview.waiting.filter((w) => this.hit(w)).map((w) => ({ ...w, when: 'presented ' + fmtDate(w.onDate) })) : [];
    }
    get hasWaiting() {
        return this.waitingRows.length > 0;
    }
    get upcomingRows() {
        return this.overview ? this.overview.upcoming.filter((w) => this.hit(w)).map((w) => ({ ...w, when: fmtDateTime(w.whenOn) })) : [];
    }
    get hasUpcoming() {
        return this.upcomingRows.length > 0;
    }
    get topRows() {
        return this.overview ? this.overview.topMatches.filter((w) => this.hit(w)).map((w) => ({ ...w, scoreText: num(w.score), barStyle: 'width:' + Math.round(w.score || 0) + '%' })) : [];
    }
    get hasTop() {
        return this.topRows.length > 0;
    }
    // Overview card counts (14-12-2026): each card shows how many rows it holds; the list scrolls inside the card
    get topCount() {
        return this.topRows.length || '';
    }
    get upcomingCount() {
        return this.upcomingRows.length || '';
    }
    get attentionCount() {
        return this.attentionRows.length || '';
    }
    get waitingCount() {
        return this.waitingRows.length || '';
    }
    openJobFromRow(event) {
        const id = event.currentTarget.dataset.job;
        const tab = event.currentTarget.dataset.tab || 'matches';
        this.go('jobs', { jobId: id, jobTab: tab, jobFilter: 'all', jobStage: undefined, jobSearch: '' });
    }
    goDrop() {
        this.go('intake');
    }
    goSearch() {
        this.go('search');
    }
    /** 22-12-2026 (CM-OVR-015): Quick start - the people ready to interview, with Book an interview. */
    goInterviews() {
        this.go('interviews');
    }

    // ------------------------------------------------------------------ jobs

    get jobFilters() {
        const jobs = this.jobs || [];
        const held = jobs.filter((j) => j.onHold).length;
        const out = JOB_FILTERS.map((f) => ({
            ...f,
            label: f.key === 'hold' ? 'On hold (' + held + ')' : f.label,
            cls: f.key === this.jobFilter ? 'is-on' : ''
        }));
        if (this.jobFilter === 'stage' && this.jobStage) {
            out.push({ key: 'stage', label: 'Stage: ' + this.jobStage + ' ×', cls: 'is-on' });
        }
        return out;
    }
    handleJobFilter(event) {
        const key = event.currentTarget.dataset.key;
        if (key === 'stage') {
            this.jobFilter = 'all';
            this.jobStage = undefined;
            return;
        }
        this.jobFilter = key;
        this.jobStage = undefined;
    }
    /** CM-360: search waits 300 ms after the last key before filtering. */
    handleJobSearch(event) {
        const v = (event.target.value || '').toLowerCase();
        window.clearTimeout(this._searchTimer);
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._searchTimer = window.setTimeout(() => {
            this.jobSearch = v;
            this.limits = { ...this.limits, jobs: PAGE };
        }, 300);
    }
    get jobItems() {
        return this.jobFiltered.slice(0, this.limits.jobs).map((j) => this.jobItem(j));
    }
    get jobMore() {
        const left = this.jobFiltered.length - this.limits.jobs;
        return left > 0 ? 'Show more (' + left + ' left)' : '';
    }
    showMore(event) {
        const k = event.currentTarget.dataset.list;
        this.limits = { ...this.limits, [k]: (this.limits[k] || PAGE) + PAGE };
    }
    moreLabel(total, key) {
        const left = total - this.limits[key];
        return left > 0 ? 'Show more (' + left + ' left)' : '';
    }
    get jobFiltered() {
        const q = this.jobSearch;
        return (this.jobs || [])
            .filter((j) => {
                if (this.jobFilter === 'hold' && !j.onHold) return false;
                if (this.jobFilter === 'stage' && this.jobStage && j.stage !== this.jobStage) return false;
                if (this.jobFilter === 'nostrong' && j.strong > 0) return false;
                if (this.jobFilter === 'notpresented' && j.presented > 0) return false;
                if (q && !((j.name || '') + ' ' + (j.client || '')).toLowerCase().includes(q)) return false;
                return true;
            });
    }
    jobItem(j) {
        const cover = [];
        for (let i = 0; i < Math.min(j.need, 8); i++) cover.push({ key: j.id + i, cls: 'cm-cover' + (i < j.presented ? ' is-done' : '') });
        return {
            ...j,
            cls: 'cm-item cm-jobitem' + (j.id === this.jobId ? ' is-on' : ''),
            bestText: num(j.best),
            meta: [j.client, j.stage].filter(Boolean).join(' · '),
            cover,
            counts: j.eligible + ' eligible · ' + j.presented + ' presented'
        };
    }
    get hasJobItems() {
        return this.jobItems.length > 0;
    }
    /** 22-12-2026 (CM-OVR-007): an empty stage says so; other filters keep the general text. */
    get jobEmptyText() {
        if (this.jobFilter === 'stage' && this.jobStage && !this.jobSearch) return 'No open job at this stage.';
        return 'No job matches this filter.';
    }
    get selectedJob() {
        if (!this.jobId) return undefined;
        const found = (this.jobs || []).find((j) => j.id === this.jobId);
        if (found) return found;
        // a job outside the open-jobs list (closed, another owner's, or a deep link): the pane reads its name itself
        if (!this.jobs) return undefined;
        return this.extraJob && this.extraJob.id === this.jobId ? this.extraJob : { id: this.jobId };
    }
    pickJob(event) {
        this.jobPickCandidate = undefined;
        this.jobId = event.currentTarget.dataset.id;
        this.jobTab = 'matches';
        this.backCandidate = undefined;
        this.syncUrl();
    }
    jobChanged() {
        this.overview = undefined;
        this.jobs = undefined;
        this.presented = undefined;
        this.loadPage();
    }

    // ------------------------------------------------------------------ uploads

    handleUploaded() {
        this.overview = undefined;
        this.jobs = undefined;
        const inbox = this.template.querySelector('c-intake-inbox');
        if (inbox) inbox.refresh();
    }

    // ------------------------------------------------------------------ lineups

    get presentedRows() {
        return this.presentedAll.slice(0, this.limits.presented);
    }
    get presentedMore() {
        return this.moreLabel(this.presentedAll.length, 'presented');
    }
    get presentedAll() {
        return (this.presented || []).filter((p) => this.hit(p)).map((p) => ({ ...p, pill: tone(p.status), when: fmtDate(p.onDate), interviewOn: p.whenOn ? fmtDateTime(p.whenOn) : '' }));
    }
    get hasPresentedRows() {
        return this.presentedRows.length > 0;
    }
    get readyJobs() {
        return (this.jobs || []).filter((j) => !j.onHold && j.strong >= 2 && j.presented === 0 && this.hit(j));
    }
    get hasReadyJobs() {
        return this.readyJobs.length > 0;
    }

    // ------------------------------------------------------------------ interviews

    get interviewRows() {
        return this.interviewAll.slice(0, this.limits.interviews);
    }
    get interviewMore() {
        return this.moreLabel(this.interviewAll.length, 'interviews');
    }
    get interviewAll() {
        const now = Date.now();
        return (this.interviews || []).filter((i) => this.hit(i)).map((i) => ({
            ...i,
            when: fmtDateTime(i.whenOn),
            cls: i.whenOn && new Date(i.whenOn).getTime() < now ? 'is-past' : ''
        }));
    }
    get hasInterviewRows() {
        return this.interviewRows.length > 0;
    }
    /** Presented people (still with the client) and strong matches, with no interview booked for that job yet. */
    get readyToInterview() {
        const booked = new Set((this.interviews || []).map((i) => i.candidateId + ':' + i.jobId));
        const out = [];
        const seen = new Set();
        const add = (r, reason, score) => {
            const k = r.candidateId + ':' + r.jobId;
            if (!r.candidateId || !r.jobId || booked.has(k) || seen.has(k)) return;
            seen.add(k);
            out.push({ key: k, candidateId: r.candidateId, candidateName: r.candidateName, jobId: r.jobId, jobName: r.jobName, reason, scoreText: num(score) });
        };
        (this.presented || [])
            .filter((p) => !['Rejected', 'Withdrawn', 'Screening Rejected', 'Joined'].includes(p.status))
            .forEach((p) => add(p, 'Presented ' + fmtDate(p.onDate) + ' · ' + (p.status || 'Presented'), null));
        ((this.overview && this.overview.topMatches) || []).forEach((t) => add(t, 'Strong match, not presented yet', t.score));
        return out.filter((r) => this.hit(r));
    }
    get hasReadyToInterview() {
        return this.readyToInterview.length > 0;
    }
    bookInterview(event) {
        const d = event.currentTarget.dataset;
        const defaults = {};
        if (d.id) defaults.Candidate_Name__c = d.id;
        if (d.job) defaults.Opportunity__c = d.job;
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: 'Interview__c', actionName: 'new' },
            state: { defaultFieldValues: encodeDefaultFieldValues(defaults), navigationLocation: 'RELATED_LIST' }
        });
    }

    // ------------------------------------------------------------------ LinkedIn check and talent pool

    // CM-LI: every Candidate account (CmLinkedInCheckController.getRows), grouped; bulk score on an explicit click only
    get liGroups() {
        const rows = this.liCheck || [];
        return LI_GROUPS.map((g) => {
            const n = rows.filter((r) => this.inGroup(r, g.key)).length;
            return { ...g, count: n, cls: g.key === this.liGroup ? 'is-on' : '' };
        });
    }
    inGroup(r, key) {
        if (key === 'all') return true;
        // CM-F2: quick filters behind the alert buttons
        if (key === 'fitnotfetched') return r.grp === 'notfetched' && (r.fits || []).length > 0;
        if (key === 'notscored') return r.grp === 'todo' && r.canScore;
        if (key === 'review') return (r.grp === 'Mismatch' || r.grp === 'Resume overstated') && (r.fits || []).length > 0;
        if (key === 'nomatch') return r.fetched && !r.matchCount;
        return r.grp === key;
    }
    handleLiGroup(event) {
        this.liGroup = event.currentTarget.dataset.key;
        this.liSelected = [];
        this.limits = { ...this.limits, li: PAGE };
    }
    /** Upfront alerts: who fits open jobs but is not fetched / not scored yet. */
    get liAlerts() {
        const rows = this.liCheck || [];
        const fit = (r) => (r.fits || []).length > 0;
        const out = [];
        const nf = rows.filter((r) => fit(r) && r.grp === 'notfetched').length;
        const ns = rows.filter((r) => r.grp === 'todo' && r.canScore).length;
        const nm = rows.filter((r) => r.fetched && !r.matchCount).length;
        const bad = rows.filter((r) => fit(r) && (r.grp === 'Mismatch' || r.grp === 'Resume overstated')).length;
        // CM-F2: short, clickable filters (full sentence in the tooltip)
        if (nf) out.push({ key: 'nf', text: nf + ' fit jobs, not fetched', title: nf + ' candidates fit open jobs (50+) but LinkedIn is not fetched', group: 'fitnotfetched' });
        if (ns) out.push({ key: 'ns', text: ns + ' fetched, not scored', title: ns + ' candidates have LinkedIn data and a job match but no LinkedIn score yet', group: 'notscored' });
        if (bad) out.push({ key: 'bad', text: bad + " LinkedIn doesn't back resume", title: bad + ' candidates who fit open jobs: LinkedIn shows Mismatch or Resume overstated', group: 'review' });
        if (nm) out.push({ key: 'nm', text: nm + ' no job match yet', title: nm + ' candidates have LinkedIn data but no job match (nightly matching is paused)', group: 'nomatch' });
        return out.map((a) => ({ ...a, cls: 'cm-li-alert' + (a.group === this.liGroup ? ' is-on' : '') }));
    }
    get hasLiAlerts() {
        return this.liAlerts.length > 0;
    }
    openLiAlert(event) {
        this.liGroup = event.currentTarget.dataset.key;
        this.liSelected = [];
        this.limits = { ...this.limits, li: PAGE };
    }
    handleLiSelect(event) {
        const id = event.target.dataset.id;
        const on = event.target.checked;
        const set = new Set(this.liSelected || []);
        if (on) set.add(id);
        else set.delete(id);
        this.liSelected = Array.from(set);
    }
    get liSelectedCount() {
        return (this.liSelected || []).length;
    }
    get liScoreSelectedLabel() {
        return 'Score selected (' + this.liSelectedCount + ')';
    }
    get liScoreSelectedDisabled() {
        return this.liScoring || this.liSelectedCount === 0;
    }
    get liReadyToScore() {
        return (this.liCheck || []).filter((r) => r.grp === 'todo' && r.canScore);
    }
    get liScoreAllLabel() {
        const n = this.liReadyToScore.length;
        return 'Score all fetched, not scored (' + Math.min(n, LI_MAX) + (n > LI_MAX ? ' of ' + n : '') + ')';
    }
    get liScoreAllDisabled() {
        return this.liScoring || this.liReadyToScore.length === 0;
    }
    askScoreSelected() {
        this.askScore(this.liSelected || []);
    }
    askScoreAll() {
        this.askScore(this.liReadyToScore.slice(0, LI_MAX).map((r) => r.candidateId));
    }
    askScore(ids) {
        if (!ids.length) return;
        if (ids.length > LI_MAX) {
            this.toast('Too many', 'At most ' + LI_MAX + ' candidates per click.', 'warning');
            return;
        }
        this.liConfirmIds = ids;
    }
    get liConfirmOpen() {
        return !!(this.liConfirmIds && this.liConfirmIds.length);
    }
    get liConfirmText() {
        const n = (this.liConfirmIds || []).length;
        return 'Score LinkedIn for ' + n + (n === 1 ? ' candidate' : ' candidates') + '? Each candidate uses Einstein prompt calls ' +
            '(job fit for up to 5 jobs and a resume comparison), so this click can use up to about ' + n * 10 + ' prompt calls. ' +
            'Only candidates with LinkedIn data and a job match are scored, one after another in the background.';
    }
    cancelScore() {
        this.liConfirmIds = undefined;
    }
    async confirmScore() {
        const ids = this.liConfirmIds || [];
        this.liConfirmIds = undefined;
        this.liScoring = true;
        try {
            const n = await scoreNow({ candidateIds: ids });
            this.liSelected = [];
            this.toast('LinkedIn scoring started', n + (n === 1 ? ' candidate is' : ' candidates are') + ' being scored one after another. Use Refresh to see the results.', 'success');
        } catch (e) {
            this.toast('Could not start scoring', errorText(e), 'error');
        } finally {
            this.liScoring = false;
        }
    }
    get liRows() {
        return this.liAll.slice(0, this.limits.li);
    }
    get liMore() {
        return this.moreLabel(this.liAll.length, 'li');
    }
    get liAll() {
        const sel = new Set(this.liSelected || []);
        const label = { notfetched: 'Not fetched', todo: 'To check' };
        return (this.liCheck || [])
            .filter((r) => this.inGroup(r, this.liGroup) && this.hit({ ...r, fitNames: (r.fits || []).map((f) => f.jobName) }))
            .map((r) => ({
                ...r,
                id: r.candidateId,
                resumeText: num(r.resumeScore),
                liText: num(r.linkedInScore),
                finalText: num(r.finalScore),
                pill: tone(r.grp),
                verdictText: label[r.grp] || r.grp,
                fitList: (r.fits || []).map((f) => ({ key: f.jobId, text: f.jobName + ' ' + num(f.score), jobId: f.jobId })),
                hasFits: (r.fits || []).length > 0,
                noMatchText: r.matchCount ? 'no open job at 50+' : 'no job match yet',
                needsFetch: !r.fetched,
                selectable: r.canScore,
                checked: sel.has(r.candidateId)
            }))
            .sort((a, b) => (b.finalScore || 0) - (a.finalScore || 0));
    }
    get hasLiRows() {
        return this.liRows.length > 0;
    }
    get poolRows() {
        return this.poolAll.slice(0, this.limits.pool);
    }
    get poolMore() {
        return this.moreLabel(this.poolAll.length, 'pool');
    }
    get poolAll() {
        const by = new Map();
        (this.matchRows || []).forEach((r) => {
            const p = by.get(r.candidateId);
            if (!p) {
                by.set(r.candidateId, { ...r, jobs: 1, finalText: num(r.finalScore), pill: tone(r.verdict), verdictText: r.verdict || 'Not checked' });
            } else {
                p.jobs++;
            }
        });
        return Array.from(by.values()).filter((p) => this.hit(p)).map((p) => ({ ...p, jobsText: p.jobs === 1 ? '1 job' : p.jobs + ' jobs' }));
    }
    get hasPoolRows() {
        return this.poolRows.length > 0;
    }
    /** 22-12-2026 (CM-POOL-004): a search that matches nobody says so; the pool itself is not empty. */
    get poolEmptyText() {
        const any = (this.matchRows || []).length > 0;
        return any ? 'No one in the talent pool matches this filter.' : 'No candidate has a 50+ match yet.';
    }
    openFetch(event) {
        if (this.phone) {
            this.toast('Use a desktop', 'LinkedIn fetch needs the Qbay LinkedIn Fetch extension in Chrome on a computer.', 'info');
            return;
        }
        this.fetchFor = event.currentTarget.dataset.id;
    }
    closeFetch() {
        this.fetchFor = undefined;
        this.matchRows = undefined;
        this.liCheck = undefined;
        this.overview = undefined;
        this.loadPage();
    }

    // ------------------------------------------------------------------ automations (read-only)

    get autoRows() {
        const a = this.automation;
        if (!a) return [];
        return this.filterAuto([
            { key: 'n', label: 'Nightly matching', value: a.nightly },
            { key: 'r', label: 'Scoring running now', value: a.running ? 'Yes' : 'No' },
            { key: 'w', label: 'Waiting for AI', value: String(a.waiting) },
            { key: 'c', label: 'AI job-fit calls today', value: String(a.aiCallsToday) },
            { key: 'l', label: 'LinkedIn AI checks today', value: String(a.linkedInScoredToday) },
            { key: 'f', label: 'My LinkedIn fetches today', value: a.fetchesToday + ' / ' + a.fetchLimit },
            { key: 'e', label: 'Scoring errors', value: String(a.errors) }
        ]);
    }
    filterAuto(rows) {
        return rows.filter((r) => this.hit(r));
    }

    // ------------------------------------------------------------------ CM-SR: search bar on every view

    /** Client-side filter over the rows already loaded: any text value of the row (name, job, client, owner, skills, location...). */
    hit(row) {
        return rowHas(row, this.viewTerm);
    }
    get viewTerm() {
        return (this.viewSearch || '').trim().toLowerCase();
    }
    get showViewSearch() {
        return SEARCH_VIEWS.includes(this.page);
    }
    get viewSearchPlaceholder() {
        return this.page === 'intake' ? 'Filter the inbox: file, candidate, job, status' : 'Search: candidate, job, client, owner, skills, location';
    }
    handleViewSearch(event) {
        const v = (event.detail && event.detail.value !== undefined ? event.detail.value : event.target.value) || '';
        window.clearTimeout(this._viewSearchTimer);
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._viewSearchTimer = window.setTimeout(() => {
            this.viewSearch = v;
            this.limits = { ...FIRST };
            this.runSearch();
        }, 300);
    }
    clearViewSearch() {
        window.clearTimeout(this._viewSearchTimer);
        this.viewSearch = '';
        this.searchHits = undefined;
    }

    // CM-F7: on Overview the box also searches the org, so jobs and candidates not on the cards are found too
    async runSearch() {
        const term = this.viewTerm;
        if (this.page !== 'overview' || term.length < 2) {
            this.searchHits = undefined;
            return;
        }
        this.searchHits = { term, loading: true, jobs: [], candidates: [] };
        try {
            const r = await searchAll({ term });
            if (term !== this.viewTerm) return;
            this.searchHits = { term, loading: false, jobs: r.jobs || [], candidates: r.candidates || [] };
        } catch (e) {
            if (term !== this.viewTerm) return;
            this.searchHits = { term, loading: false, jobs: [], candidates: [], error: errorText(e) };
        }
    }
    get showResults() {
        return this.isOverview && this.viewTerm.length >= 2;
    }
    get resultsLoading() {
        return !this.searchHits || this.searchHits.loading;
    }
    get resultJobs() {
        // open jobs already loaded here (owner, client, stage) first, then the org search
        const seen = new Set();
        const out = [];
        (this.jobs || []).filter((j) => this.hit(j)).forEach((j) => {
            seen.add(j.id);
            out.push({ id: j.id, name: j.name, sub: [j.client, j.stage, j.owner].filter(Boolean).join(' · ') });
        });
        ((this.searchHits && this.searchHits.jobs) || []).forEach((j) => {
            if (!seen.has(j.id)) out.push({ id: j.id, name: j.name, sub: j.sub });
        });
        return out.slice(0, 15);
    }
    get resultCandidates() {
        return ((this.searchHits && this.searchHits.candidates) || []).map((c) => ({ id: c.id, name: c.name, sub: c.sub }));
    }
    get hasResultJobs() {
        return this.resultJobs.length > 0;
    }
    get hasResultCandidates() {
        return this.resultCandidates.length > 0;
    }
    get noResults() {
        return !this.resultsLoading && !this.hasResultJobs && !this.hasResultCandidates;
    }
    get resultsError() {
        return this.searchHits && this.searchHits.error;
    }
    get resultsTitle() {
        const n = this.resultJobs.length + this.resultCandidates.length;
        return this.resultsLoading ? 'Searching for "' + this.viewSearch.trim() + '"…' : n + ' result' + (n === 1 ? '' : 's') + ' for "' + this.viewSearch.trim() + '"';
    }
    get noResultsText() {
        return 'No matches for "' + this.viewSearch.trim() + '"';
    }
    openResultJob(event) {
        const jobId = event.currentTarget.dataset.job;
        this.clearViewSearch();
        this.go('jobs', { jobId, jobTab: 'j360', jobFull: true, backCandidate: undefined, jobFilter: 'all', jobStage: undefined, jobSearch: '' });
    }

    // ------------------------------------------------------------------ CM-M1 / CM-M2: phone menu, bottom bar, + Create

    get bottomItems() {
        return BOTTOM_BAR.map((b) => ({
            ...b,
            cls: 'cm-bb-item' + ((b.key === 'more' ? this.menuOpen : !this.menuOpen && canon(b.key) === this.page) ? ' is-on' : '')
        }));
    }
    handleBottom(event) {
        const key = event.currentTarget.dataset.key;
        this.createOpen = false;
        if (key === 'more') {
            this.menuOpen = !this.menuOpen;
            return;
        }
        this.menuOpen = false;
        this.go(key);
    }
    toggleMenu() {
        this.createOpen = false;
        this.menuOpen = !this.menuOpen;
    }
    closeMenu() {
        this.menuOpen = false;
    }
    get createItems() {
        return CREATE_ITEMS;
    }
    toggleCreate() {
        this.menuOpen = false;
        this.createOpen = !this.createOpen;
    }
    closeCreate() {
        this.createOpen = false;
    }
    handleCreate(event) {
        const key = event.currentTarget.dataset.key;
        const item = CREATE_ITEMS.find((c) => c.key === key);
        this.createOpen = false;
        if (!item) return;
        if (item.page) {
            this.go(item.page);
            return;
        }
        this[NavigationMixin.Navigate]({ type: 'standard__objectPage', attributes: { objectApiName: item.object, actionName: 'new' } });
    }
    // ------------------------------------------------------------------ CM-NAV: open records inside the tab

    recId; // record whose details panel is open (URL c__rec)
    openRecId; // details panel on the Leads / Accounts / Opportunities page
    openRecName;
    recordPanel; // { id, objectApiName, name } details panel for any other record, on top of the current page

    /** An openrecord event from a link inside the tab: cancel it (so the link does not leave) and open it here. */
    handleOpenRecord(event) {
        const id = event.detail && event.detail.recordId;
        if (!id) return;
        event.preventDefault();
        event.stopPropagation();
        this.openRecordInTab(id, event.detail.panel === true);
    }
    /**
     * Candidate -> Candidate 360; job, or a JD / SOW of a job -> Job 360; client account, other opportunity or lead
     * -> that page with the record's details panel; anything else, or asPanel -> a details panel on top of the
     * current page (Candidate 360 stays open behind it).
     */
    async openRecordInTab(id, asPanel) {
        this.recId = id; // set first, so the URL change that follows does not open it twice
        let k;
        try {
            k = await recordKind({ recordId: id });
        } catch (e) {
            this.recId = undefined;
            this.toast('Could not open the record', errorText(e), 'error');
            return;
        }
        if (this.recId !== id) return; // another record was opened meanwhile
        const page = asPanel ? undefined : { client: 'accounts', opportunity: 'opps', lead: 'leads' }[k.kind];
        if (asPanel) {
            this.recordPanel = { id, objectApiName: k.objectApiName, name: k.name || '' };
            this.syncUrl();
        } else if (k.kind === 'candidate') {
            this.recId = undefined;
            this.profileId = k.recordId;
            this.profileFromJob = undefined;
            this.syncUrl();
        } else if (k.kind === 'job') {
            this.recId = undefined;
            this.openWorkspaceJob({ detail: { jobId: k.jobId, jobName: k.jobName } });
        } else if (page) {
            this.go(page, { recId: id, openRecId: id, openRecName: k.name });
        } else {
            this.recordPanel = { id, objectApiName: k.objectApiName, name: k.name || '' };
            if (k.note) this.toast('Opened here', k.note, 'info');
            this.syncUrl();
        }
    }
    clearOpenRecord() {
        this.recId = undefined;
        this.openRecId = undefined;
        this.openRecName = undefined;
        this.recordPanel = undefined;
    }
    /** The details panel was closed: forget it in the URL too. */
    recordDrawerClosed() {
        if (!this.recId) return;
        this.clearOpenRecord();
        this.syncUrl();
    }

    // ------------------------------------------------------------------ navigation helpers

    openRecord(event) {
        const id = event.currentTarget.dataset.id;
        if (!id) return;
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId: id, actionName: 'view' } });
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}