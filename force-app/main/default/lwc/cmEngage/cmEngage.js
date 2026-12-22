import { LightningElement, api, track } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getActivities from '@salesforce/apex/CmWorkspaceController.getActivities';
import completeTask from '@salesforce/apex/CmWorkspaceController.completeTask';
import getTeamFeed from '@salesforce/apex/CmWorkspaceController.getTeamFeed';
import postFeedWithFile from '@salesforce/apex/CmWorkspaceController.postFeedWithFile';
import addFeedComment from '@salesforce/apex/CmWorkspaceController.addFeedComment';
import USER_ID from '@salesforce/user/Id';

/**
 * Candidate Matching - Engage (07-12-2026, CM-04).
 * mode = tasks   : My open / Overdue / This week (same idea as My Tasks) + New task, Log a call, New event in a modal
 *        email   : write to a candidate (existing candidateSendMessage composer) or a client contact, and the sent history
 *        chatter : team feed on accounts and opportunities, post with an optional @mention
 * Writes use Lightning Data Service forms (validation rules and automation apply); nothing here touches email/WhatsApp intake.
 */
const TASK_VIEWS = [
    { key: 'mine', label: 'My open' },
    { key: 'overdue', label: 'Overdue' },
    { key: 'week', label: 'This week' }
];
const NEW_KINDS = {
    task: { title: 'New task', object: 'Task', fields: ['Subject', 'ActivityDate', 'Priority', 'Status', 'WhoId', 'WhatId', 'Description'] },
    call: { title: 'Log a call', object: 'Task', fields: ['Subject', 'WhoId', 'WhatId', 'Description'] },
    event: { title: 'New event', object: 'Event', fields: ['Subject', 'StartDateTime', 'EndDateTime', 'Location', 'WhoId', 'WhatId', 'Description'] }
};
const KIND_ICON = { task: 'standard:task', call: 'standard:log_a_call', event: 'standard:event' };
const COMM_TABS = [{ key: 'all', label: 'Sent messages', rts: [], note: 'email and WhatsApp sent to candidates, newest first' }];
const COMM_COLS = [
    { label: 'Name', field: 'Name' },
    { label: 'Candidate', field: 'Candidate_Account__r.Name' },
    { label: 'Channel', field: 'Channel__c' },
    { label: 'Subject', field: 'Subject__c' },
    { label: 'To', field: 'Recipient__c' },
    { label: 'Status', field: 'Delivery_Status__c' },
    { label: 'Sent', field: 'Sent_Date__c', type: 'date' },
    { label: 'By', field: 'CreatedBy.Name' }
];
const COMM_FILTERS = [
    { field: 'Channel__c', label: 'Channel' },
    { field: 'Delivery_Status__c', label: 'Status' }
];
const FEED_PAGE = 30;

export default class CmEngage extends NavigationMixin(LightningElement) {
    @api mode = 'tasks';
    /** CM-LD: the page header has the Refresh button */
    @api hideRefresh = false;
    get showRefresh() {
        return !this.hideRefresh;
    }

    // ---------------------------------------------------------------- shared
    loading = false;
    error;
    _loadedMode;

    connectedCallback() {
        this.load();
    }
    renderedCallback() {
        if (this._loadedMode !== this.mode) this.load();
    }
    get isTasks() {
        return this.mode === 'tasks';
    }
    get isEmail() {
        return this.mode === 'email';
    }
    get isChatter() {
        return this.mode === 'chatter';
    }
    load() {
        this._loadedMode = this.mode;
        if (this.isTasks) this.loadTasks();
        else if (this.isChatter) this.loadFeed();
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
    message(e) {
        return (e && e.body && e.body.message) || (e && e.message) || 'Something went wrong.';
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
    openRecord(event) {
        const id = event.currentTarget.dataset.id;
        if (!id) return;
        if (this.openInTab(id, false)) return;
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId: id, actionName: 'view' } });
    }

    // ---------------------------------------------------------------- tasks & events
    taskView = 'mine';
    @track activities = [];
    newKind;

    get taskViews() {
        return TASK_VIEWS.map((v) => ({ ...v, cls: v.key === this.taskView ? 'is-on' : '' }));
    }
    handleTaskView(event) {
        this.taskView = event.currentTarget.dataset.key;
        this.loadTasks();
    }
    async loadTasks() {
        this.loading = true;
        this.error = undefined;
        try {
            this.activities = await getActivities({ view: this.taskView });
        } catch (e) {
            this.error = this.message(e);
            this.activities = [];
        } finally {
            this.loading = false;
        }
    }
    get activityRows() {
        return (this.activities || []).map((a) => ({
            ...a,
            icon: KIND_ICON[a.kind] || KIND_ICON.task,
            kindLabel: a.kind === 'event' ? 'Event' : a.kind === 'call' ? 'Call' : 'Task',
            isTask: a.kind !== 'event',
            when: a.startOn ? this.fmtDateTime(a.startOn) : a.dueOn ? this.fmtDate(a.dueOn) : 'No date',
            whenCls: 'cm-en-when' + (a.overdue ? ' is-late' : ''),
            meta: [a.whoName, a.whatName].filter((x) => !!x).join(' · ')
        }));
    }
    get hasActivities() {
        return this.activityRows.length > 0;
    }
    get noActivities() {
        return !this.loading && !this.error && !this.hasActivities;
    }
    get noFeed() {
        return !this.loading && !this.error && !this.hasFeed;
    }
    get countText() {
        const n = this.activityRows.length;
        return n === 1 ? '1 item' : n + ' items';
    }
    fmtDate(d) {
        const [y, m, day] = String(d).split('-').map(Number);
        return new Date(y, m - 1, day).toLocaleDateString(undefined, { day: '2-digit', month: 'short', year: 'numeric' });
    }
    fmtDateTime(d) {
        return new Date(d).toLocaleString(undefined, { day: '2-digit', month: 'short', hour: '2-digit', minute: '2-digit' });
    }
    async handleComplete(event) {
        const id = event.currentTarget.dataset.id;
        try {
            await completeTask({ taskId: id });
            // CM-MSG-5: name the task
            const row = (this.activityRows || []).find((r) => r.id === id);
            this.toast('Task completed', (row && row.subject ? '"' + row.subject + '"' : 'The task') + ' is marked as completed and removed from your open list.', 'success');
            this.loadTasks();
        } catch (e) {
            this.toast('Could not complete', this.message(e), 'error');
        }
    }
    openNew(event) {
        this.newKind = event.currentTarget.dataset.kind;
    }
    closeNew() {
        this.newKind = undefined;
    }
    get newForm() {
        if (!this.newKind) return undefined;
        const k = NEW_KINDS[this.newKind];
        return { ...k, key: this.newKind };
    }
    handleNewSubmit(event) {
        event.preventDefault();
        const fields = { ...event.detail.fields };
        if (this.newKind === 'call') {
            // logged calls are completed tasks dated today, as the standard Log a Call action does
            fields.TaskSubtype = 'Call';
            fields.Status = 'Completed';
            fields.ActivityDate = new Date().toISOString().slice(0, 10);
            if (!fields.Subject) fields.Subject = 'Call';
        }
        this.template.querySelector('lightning-record-edit-form.cm-en-form').submit(fields);
    }
    handleNewSuccess() {
        const label = NEW_KINDS[this.newKind].title;
        this.newKind = undefined;
        this.toast(label + ' saved', 'It is now on the Tasks & events list.', 'success');
        this.loadTasks();
    }
    handleNewError(event) {
        this.toast('Could not save', (event.detail && event.detail.message) || '', 'error');
    }

    // ---------------------------------------------------------------- email
    emailTab = 'write';
    toWhom = 'candidate';
    candidateId;
    contactId;

    get emailTabs() {
        return [
            { key: 'write', label: 'Write', cls: this.emailTab === 'write' ? 'is-on' : '' },
            { key: 'sent', label: 'Sent', cls: this.emailTab === 'sent' ? 'is-on' : '' }
        ];
    }
    handleEmailTab(event) {
        this.emailTab = event.currentTarget.dataset.key;
    }
    get isWrite() {
        return this.emailTab === 'write';
    }
    get toOptions() {
        return [
            { label: 'Candidate', value: 'candidate' },
            { label: 'Client contact', value: 'contact' }
        ];
    }
    handleToWhom(event) {
        this.toWhom = event.detail.value;
    }
    get toCandidate() {
        return this.toWhom === 'candidate';
    }
    get candidateFilter() {
        return { criteria: [{ fieldPath: 'RecordType.DeveloperName', operator: 'eq', value: 'Candidates' }] };
    }
    handleCandidate(event) {
        this.candidateId = event.detail.recordId || undefined;
    }
    handleContact(event) {
        this.contactId = event.detail.recordId || undefined;
    }
    openContactEmail() {
        // the standard email composer lives in the contact's Activity panel
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId: this.contactId, actionName: 'view' } });
    }
    get commTabs() {
        return COMM_TABS;
    }
    get commCols() {
        return COMM_COLS;
    }
    get commFilters() {
        return COMM_FILTERS;
    }

    // ---------------------------------------------------------------- chatter
    @track feed = [];
    feedParentId;
    feedLimit = FEED_PAGE;
    postParentId;
    postText = '';
    mentionId;
    posting = false;

    async loadFeed() {
        this.loading = true;
        this.error = undefined;
        try {
            this.feed = await getTeamFeed({ parentId: this.feedParentId || null, limitSize: this.feedLimit });
        } catch (e) {
            this.error = this.message(e);
            this.feed = [];
        } finally {
            this.loading = false;
        }
    }
    get feedRows() {
        return (this.feed || []).map((f) => ({
            ...f,
            when: this.fmtDateTime(f.whenOn),
            icon: f.parentType === 'Account' ? 'standard:account' : 'standard:opportunity',
            commentText: f.comments ? f.comments + (f.comments === 1 ? ' comment' : ' comments') : '',
            // 22-12-2026 (QA CM-CHT-005 / 006): comments, comment box and the attached file
            commentRows: (f.commentList || []).map((c) => ({ ...c, when: this.fmtDateTime(c.whenOn) })),
            hasComments: (f.commentList || []).length > 0,
            commenting: this.commentFor === f.id,
            hasFile: !!f.fileId
        }));
    }
    get hasFeed() {
        return this.feedRows.length > 0;
    }
    get canMoreFeed() {
        return (this.feed || []).length >= this.feedLimit && this.feedLimit < 200;
    }
    moreFeed() {
        this.feedLimit = Math.min(this.feedLimit + FEED_PAGE, 200);
        this.loadFeed();
    }
    feedOn = 'all';
    get feedOnOptions() {
        return [
            { label: 'All accounts and opportunities', value: 'all' },
            { label: 'One opportunity', value: 'Opportunity' },
            { label: 'One account', value: 'Account' }
        ];
    }
    handleFeedOn(event) {
        this.feedOn = event.detail.value;
        if (this.feedParentId) {
            this.feedParentId = undefined;
            this.feedLimit = FEED_PAGE;
            this.loadFeed();
        }
    }
    get feedOnOpp() {
        return this.feedOn === 'Opportunity';
    }
    get feedOnAccount() {
        return this.feedOn === 'Account';
    }
    handleFeedParent(event) {
        this.feedParentId = event.detail.recordId || undefined;
        this.feedLimit = FEED_PAGE;
        this.loadFeed();
    }
    handlePostParent(event) {
        this.postParentId = event.detail.recordId || undefined;
    }
    postTo = 'Opportunity';
    get postToOptions() {
        return [
            { label: 'Opportunity', value: 'Opportunity' },
            { label: 'Account', value: 'Account' }
        ];
    }
    handlePostTo(event) {
        this.postTo = event.detail.value;
        this.postParentId = undefined;
    }
    get postToOpp() {
        return this.postTo === 'Opportunity';
    }
    handlePostText(event) {
        this.postText = event.detail.value;
    }
    handleMention(event) {
        this.mentionId = event.detail.recordId || undefined;
    }
    get userFilter() {
        return { criteria: [{ fieldPath: 'IsActive', operator: 'eq', value: true }] };
    }
    get postDisabled() {
        return this.posting || !this.postParentId || (!(this.postText || '').trim() && !this.postFile);
    }
    // 22-12-2026 (QA CM-CHT-006): one file can go with the post
    userId = USER_ID;
    postFile;
    get postFileName() {
        return this.postFile ? this.postFile.name : '';
    }
    handlePostFile(event) {
        const f = (event.detail.files || [])[0];
        if (f) this.postFile = { id: f.documentId, name: f.name };
    }
    removePostFile() {
        this.postFile = undefined;
    }
    openFile(event) {
        const id = event.currentTarget.dataset.id;
        this[NavigationMixin.Navigate]({ type: 'standard__namedPage', attributes: { pageName: 'filePreview' }, state: { selectedRecordId: id } });
    }
    // 22-12-2026 (QA CM-CHT-005): comment on a post
    commentFor;
    commentText = '';
    commentSaving = false;
    startComment(event) {
        this.commentFor = event.currentTarget.dataset.id;
        this.commentText = '';
    }
    cancelComment() {
        this.commentFor = undefined;
        this.commentText = '';
    }
    handleCommentText(event) {
        this.commentText = event.detail.value;
    }
    get commentDisabled() {
        return this.commentSaving || !(this.commentText || '').trim();
    }
    async saveComment() {
        this.commentSaving = true;
        try {
            await addFeedComment({ feedItemId: this.commentFor, text: this.commentText.trim() });
            this.toast('Comment added', 'Your comment is under the post.', 'success');
            this.cancelComment();
            this.loadFeed();
        } catch (e) {
            this.toast('Could not add the comment', this.message(e), 'error');
        } finally {
            this.commentSaving = false;
        }
    }
    async handlePost() {
        this.posting = true;
        try {
            await postFeedWithFile({
                parentId: this.postParentId,
                text: (this.postText || '').trim(),
                mentionUserId: this.mentionId || null,
                contentDocumentId: this.postFile ? this.postFile.id : null
            });
            this.postText = '';
            this.postFile = undefined;
            this.toast('Posted', "Your post is on the selected record's Chatter feed.", 'success');
            this.loadFeed();
        } catch (e) {
            this.toast('Could not post', this.message(e), 'error');
        } finally {
            this.posting = false;
        }
    }
    @api
    refresh() {
        this.load();
    }
}