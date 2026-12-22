import { LightningElement, track } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getConfig from '@salesforce/apex/IntakeConfigController.getConfig';
import getPreview from '@salesforce/apex/IntakeConfigController.getPreview';
import saveFields from '@salesforce/apex/IntakeConfigController.saveFields';
import saveMessages from '@salesforce/apex/IntakeConfigController.saveMessages';
import restoreChange from '@salesforce/apex/IntakeConfigController.restoreChange';
import retryJob from '@salesforce/apex/IntakeConfigController.retryJob';
import sendTestToMe from '@salesforce/apex/IntakeConfigController.sendTestToMe';
import checkMailboxConnection from '@salesforce/apex/IntakeConfigController.checkMailboxConnection';
import saveMailbox from '@salesforce/apex/IntakeConfigController.saveMailbox';

/**
 * Intake Configuration tab: every email ingestion setting on one screen, in plain words.
 * Saving goes through IntakeConfigController (validation, history, Salesforce applies the change in a few seconds).
 * Inbound mailbox settings are saved at once through the org's own API (Named Credential Intake_Self).
 */
const SECTIONS = [
    { name: 'overview', group: 'status', label: 'Overview', icon: 'utility:home', help: 'Health of email ingestion at a glance.' },
    { name: 'activity', group: 'status', label: 'Activity', icon: 'utility:chart', help: 'Emails of the last 7 days and recent errors.' },
    { name: 'general', group: 'receive', label: 'On / off', icon: 'utility:power', help: 'Switch email processing on or off.' },
    { name: 'mailbox', group: 'receive', label: 'Inbound mailbox', icon: 'utility:inbox', help: 'The intake email address: whether it accepts email, from whom, and its security checks.' },
    { name: 'senders', group: 'receive', label: 'Who can send', icon: 'utility:people', help: 'Extra checks on the sender, after the mailbox has accepted the email.' },
    { name: 'files', group: 'receive', label: 'Files and email text', icon: 'utility:file', help: 'Which files are read and the limits that apply.' },
    { name: 'retry', group: 'receive', label: 'Automatic retries', icon: 'utility:refresh', help: 'What happens when a file fails for a temporary reason.' },
    { name: 'ack', group: 'reply', label: 'Reply to the sender', icon: 'utility:email', help: 'The summary email the sender gets when all files are finished.' },
    { name: 'branding', group: 'reply', label: 'Reply look', icon: 'utility:brush', help: 'Logo, colour and sign-off of the reply.' },
    { name: 'wording', group: 'reply', label: 'Email wording', icon: 'utility:edit', help: 'Every sentence of the reply and of the failure alert.' },
    { name: 'alerts', group: 'reply', label: 'Failure alerts', icon: 'utility:warning', help: 'Who is told when a file could not be processed.' },
    { name: 'history', group: 'records', label: 'Change history', icon: 'utility:clock', help: 'Every change made here, with a Restore button.' }
];
const NAV_GROUPS = [
    { name: 'status', label: 'Status' },
    { name: 'receive', label: 'Receiving email' },
    { name: 'reply', label: 'Replies and alerts' },
    { name: 'records', label: 'Records' }
];
const SETTING_SECTIONS = ['general', 'senders', 'files', 'retry', 'ack', 'branding', 'alerts'];
const STATUS_ORDER = ['Completed', 'Duplicate', 'Needs Review', 'Rejected', 'Failed', 'Queued', 'New'];

export default class IntakeConfiguration extends NavigationMixin(LightningElement) {
    @track config;
    @track drafts = {};        // key -> draft value (key = record|apiName)
    @track msgDrafts = {};     // message key -> friendly text
    section = 'overview';
    loading = true;
    saving = false;
    error;
    showAdvanced = false;
    reviewOpen = false;
    @track reviewRows = [];
    reviewKind;                // 'fields' | 'messages' | 'wordingSwitch'
    previewHtml;
    previewSubject;
    previewLoading = false;
    pollTimer;
    pollCount = 0;
    pendingGroup;              // change group of the last save, until Salesforce has applied it
    openGroups = [];
    @track mbDrafts = {};      // mailbox key -> draft value
    @track reviewWarnings = [];
    mailboxConn;               // result of checkMailboxConnection
    mailboxConnLoading = false;

    connectedCallback() {
        this.load();
    }

    disconnectedCallback() {
        this.stopPolling();
    }

    // ------------------------------------------------------------------ loading

    async load(keepDrafts) {
        this.loading = !this.config;
        try {
            const data = await getConfig();
            this.config = data;
            this.error = undefined;
            if (!keepDrafts) {
                this.drafts = {};
                this.msgDrafts = {};
                this.mbDrafts = {};
            }
            if (data.applying) this.startPolling(); else this.stopPolling();
        } catch (e) {
            this.error = this.message(e);
        } finally {
            this.loading = false;
        }
    }

    /**
     * Polls until the change group of the last save is finished (all its history rows Applied or Failed).
     * Without a group (page opened while something was applying) it waits until nothing is applying.
     */
    startPolling(groupId) {
        if (groupId) this.pendingGroup = groupId;
        if (this.pollTimer) return;
        this.pollCount = 0;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.pollTimer = setInterval(async () => {
            this.pollCount++;
            try {
                const data = await getConfig();
                this.config = data;
                const group = this.pendingGroup;
                const rows = group ? (data.history || []).filter((h) => h.Change_Group__c === group) : [];
                const groupDone = group && rows.length > 0 && rows.every((h) => h.Status__c !== 'Applying');
                if (groupDone) {
                    this.stopPolling();
                    this.afterApplied(rows);
                } else if (!group && !data.applying) {
                    this.stopPolling();
                } else if (this.pollCount > 60) {
                    this.stopPolling();
                    this.toast('Still applying', 'Salesforce has not finished yet. Check Change history in a minute.', 'warning');
                }
            } catch (e) {
                this.stopPolling();
            }
        }, 3000);
    }

    stopPolling() {
        if (this.pollTimer) {
            clearInterval(this.pollTimer);
            this.pollTimer = undefined;
        }
    }

    afterApplied(rows) {
        this.pendingGroup = undefined;
        const failed = (rows || []).filter((h) => h.Status__c === 'Failed');
        if (failed.length) {
            this.toast('Some changes could not be applied', failed[0].Result_Message__c || 'See Change history for details.', 'error', 'sticky');
        } else {
            this.toast('Changes applied', 'The new settings are now in use.', 'success');
        }
        this.drafts = {};
        this.msgDrafts = {};
        this.mbDrafts = {};
        if (this.previewHtml) this.loadPreview();
    }

    // ------------------------------------------------------------------ navigation

    get navGroups() {
        return NAV_GROUPS.map((g) => ({
            ...g,
            items: SECTIONS.filter((s) => s.group === g.name).map((s) => ({
                ...s,
                cls: 'nav-item' + (s.name === this.section ? ' nav-item_active' : ''),
                current: s.name === this.section ? 'page' : null
            }))
        }));
    }

    get currentSection() {
        return SECTIONS.find((s) => s.name === this.section);
    }

    handleNav(event) {
        this.openSection(event.currentTarget.dataset.name);
    }

    goTo(e) {
        this.openSection(e.currentTarget.dataset.name);
    }

    openSection(name) {
        if (!name || name === this.section) return;
        const unsavedHere = (SETTING_SECTIONS.includes(this.section) && this.hasUnsaved)
            || (this.section === 'mailbox' && this.mailboxChanges.length > 0)
            || (this.section === 'wording' && this.changedMessages.length > 0);
        if (unsavedHere) {
            this.toast('You have unsaved changes', 'They are kept until you leave the page. Come back to save or cancel them.', 'warning');
        }
        this.section = name;
        if ((name === 'ack' || name === 'branding' || name === 'wording') && !this.previewHtml) this.loadPreview();
        if (name === 'mailbox' && !this.mailboxConn) this.checkConnection();
    }

    get isOverview() { return this.section === 'overview'; }
    get isSettingsSection() { return SETTING_SECTIONS.includes(this.section); }
    get isWording() { return this.section === 'wording'; }
    get isMailbox() { return this.section === 'mailbox'; }
    get isActivity() { return this.section === 'activity'; }
    get isHistory() { return this.section === 'history'; }
    get isRetry() { return this.section === 'retry'; }
    get isSenders() { return this.section === 'senders'; }
    get showPreviewPanel() { return ['ack', 'branding', 'wording'].includes(this.section); }

    get canEdit() { return this.config && this.config.canEdit; }
    get readOnly() { return !this.canEdit; }
    get applying() { return this.config && this.config.applying; }

    // ------------------------------------------------------------------ settings fields

    key(f) { return f.record + '|' + f.apiName; }

    originalValue(f) {
        if (f.kind === 'toggle') return f.value === true;
        if (f.value === null || f.value === undefined) return '';
        if (f.kind === 'domains' || f.kind === 'emails') return String(f.value).split(/[,;]+/).map((s) => s.trim()).filter((s) => s).join('\n');
        return String(f.value);
    }

    draftValue(f) {
        const k = this.key(f);
        return Object.prototype.hasOwnProperty.call(this.drafts, k) ? this.drafts[k] : this.originalValue(f);
    }

    isChanged(f) {
        const k = this.key(f);
        if (!Object.prototype.hasOwnProperty.call(this.drafts, k)) return false;
        return this.normal(f, this.drafts[k]) !== this.normal(f, this.originalValue(f));
    }

    normal(f, v) {
        if (f.kind === 'toggle') return v === true || v === 'true' ? 'true' : 'false';
        if (f.kind === 'choices' || f.kind === 'domains' || f.kind === 'emails') {
            // a space does not separate domains or addresses (NEW-38)
            return String(v || '').split(f.kind === 'choices' ? /[,;\s]+/ : /[,;\r\n]+/).map((s) => s.trim().toLowerCase()).filter((s) => s).sort().join(',');
        }
        if (f.kind === 'number') return v === '' || v === null || v === undefined ? '' : String(Number(v));
        return String(v === null || v === undefined ? '' : v).trim();
    }

    get sectionFields() {
        if (!this.config) return [];
        return this.config.fields
            .filter((f) => f.section === this.section && (this.showAdvanced || !f.advanced))
            .map((f) => this.viewField(f));
    }

    get hasAdvanced() {
        return this.config && this.config.fields.some((f) => f.section === this.section && f.advanced);
    }

    get advancedLabel() {
        return this.showAdvanced ? 'Hide advanced settings' : 'Show advanced settings';
    }

    toggleAdvanced() {
        this.showAdvanced = !this.showAdvanced;
    }

    viewField(f) {
        const v = this.draftValue(f);
        const changed = this.isChanged(f);
        const blank = v === '' || v === null || v === undefined;
        let defaultHint;
        if (f.kind !== 'toggle' && f.defaultText !== null && f.defaultText !== undefined && f.defaultText !== '') {
            defaultHint = blank ? 'Empty: the built-in value is used (' + f.defaultText + (f.unit ? ' ' + f.unit : '') + ').'
                : 'Built-in value: ' + f.defaultText + (f.unit ? ' ' + f.unit : '');
        }
        const opts = (f.options || []).map((o) => ({ label: o.label, value: o.value }));
        return {
            ...f,
            key: this.key(f),
            draft: v,
            toggleValue: v === true || v === 'true',
            choiceValue: f.kind === 'choices' ? String(v || '').split(/[,;]+/).map((s) => s.trim()).filter((s) => s) : [],
            optionList: opts,
            changed,
            cardClass: 'field' + (changed ? ' field_changed' : ''),
            isToggle: f.kind === 'toggle',
            isNumber: f.kind === 'number',
            isText: f.kind === 'text' || f.kind === 'url',
            isList: f.kind === 'domains' || f.kind === 'emails',
            isChoices: f.kind === 'choices',
            isAddress: f.kind === 'address',
            isColour: f.kind === 'colour',
            listPlaceholder: f.kind === 'domains' ? 'One domain per line, e.g. quadrobay.com' : 'One email address per line',
            unitLabel: f.unit,
            defaultHint,
            canReset: this.canEdit && f.kind !== 'toggle' && f.kind !== 'choices' && !blank,
            minValue: f.min,
            maxValue: f.max,
            maxLength: f.kind === 'text' || f.kind === 'url' ? f.max : undefined,
            colourText: v || f.defaultText || '#EA6630'
        };
    }

    findField(key) {
        return this.config.fields.find((f) => this.key(f) === key);
    }

    setDraft(key, value) {
        this.drafts = { ...this.drafts, [key]: value };
    }

    handleToggle(e) { this.setDraft(e.target.dataset.key, e.target.checked); }
    handleInput(e) { this.setDraft(e.target.dataset.key, e.target.value); }
    handleChoices(e) { this.setDraft(e.target.dataset.key, (e.detail.value || []).join(',')); }
    handleReset(e) { this.setDraft(e.currentTarget.dataset.key, ''); }

    get sectionChanges() {
        if (!this.config) return [];
        return this.config.fields.filter((f) => f.section === this.section && this.isChanged(f));
    }

    get hasSectionChanges() { return this.sectionChanges.length > 0; }
    get saveDisabled() { return !this.hasSectionChanges || this.saving || this.applying || this.readOnly; }

    get hasUnsaved() {
        return this.config && this.config.fields.some((f) => this.isChanged(f));
    }

    cancelSection() {
        const drafts = { ...this.drafts };
        this.config.fields.filter((f) => f.section === this.section).forEach((f) => delete drafts[this.key(f)]);
        this.drafts = drafts;
    }

    openReview() {
        // client-side checks first, in plain words
        const problems = [];
        this.sectionChanges.forEach((f) => {
            const v = this.drafts[this.key(f)];
            if (f.kind === 'number' && v !== '' && v !== null) {
                const n = Number(v);
                if (!Number.isInteger(n)) problems.push(`"${f.label}" must be a whole number.`);
                else if (f.min !== null && f.min !== undefined && n < f.min) problems.push(`"${f.label}" must be at least ${f.min}.`);
                else if (f.max !== null && f.max !== undefined && n > f.max) problems.push(`"${f.label}" must be at most ${f.max}.`);
            }
            if (f.kind === 'choices' && f.apiName === 'Allowed_Extensions__c' && !String(v || '').trim()) {
                problems.push(`"${f.label}": choose at least one file type.`);
            }
        });
        if (problems.length) {
            this.toast('Please check these values', problems.join(' '), 'error', 'sticky');
            return;
        }
        this.reviewKind = 'fields';
        this.reviewWarnings = [];
        this.reviewRows = this.sectionChanges.map((f) => ({
            key: this.key(f),
            label: f.label,
            before: this.show(f, this.originalValue(f)),
            after: this.show(f, this.drafts[this.key(f)])
        }));
        this.reviewOpen = true;
    }

    show(f, v) {
        if (f.kind === 'toggle') return v === true || v === 'true' ? 'On' : 'Off';
        if (v === '' || v === null || v === undefined) return 'Built-in value' + (f.defaultText ? ' (' + f.defaultText + ')' : '');
        if (f.kind === 'choices') {
            return String(v).split(/[,;]+/).map((x) => {
                const o = (f.options || []).find((p) => p.value.toLowerCase() === x.trim().toLowerCase());
                return o ? o.label : x;
            }).join(', ');
        }
        if (f.kind === 'domains' || f.kind === 'emails') return String(v).split(/[,;\r\n]+/).map((s) => s.trim()).filter((s) => s).join(', ');
        if (f.kind === 'address' && !v) return 'The system user';
        return String(v) + (f.unit && f.kind === 'number' ? ' ' + f.unit : '');
    }

    closeReview() {
        this.reviewOpen = false;
    }

    async confirmReview() {
        this.saving = true;
        let groupId;
        try {
            if (this.reviewKind === 'fields') {
                const changes = {};
                const original = {};
                let record;
                this.sectionChanges.forEach((f) => {
                    record = f.record;
                    let v = this.drafts[this.key(f)];
                    if (f.kind === 'domains' || f.kind === 'emails') v = String(v || '').split(/[,;\r\n]+/).map((s) => s.trim()).filter((s) => s).join(',');
                    changes[f.apiName] = f.kind === 'toggle' ? v === true || v === 'true' : v;
                    original[f.apiName] = f.value === undefined ? null : f.value;
                });
                groupId = await saveFields({ record, changes, original, section: this.currentSection.label });
            } else if (this.reviewKind === 'messages') {
                const texts = {};
                const original = {};
                this.changedMessages.forEach((m) => {
                    texts[m.key] = this.fromFriendly(this.msgDrafts[m.key], m);
                    original[m.key] = m.customText || '';
                });
                groupId = await saveMessages({ texts, original });
            } else if (this.reviewKind === 'mailbox') {
                const changes = {};
                const original = {};
                this.mailboxChanges.forEach((f) => {
                    let v = this.mbDrafts[f.apiName];
                    if (f.kind === 'senders') v = String(v || '').split(/[,;\r\n]+/).map((s) => s.trim()).filter((s) => s).join(',');
                    changes[f.apiName] = f.kind === 'toggle' ? v === true || v === 'true' : v;
                    original[f.apiName] = f.value === undefined ? null : f.value;
                });
                groupId = await saveMailbox({ changes, original });
            } else if (this.reviewKind === 'wordingSwitch') {
                const f = this.wordingSwitchField;
                groupId = await saveFields({
                    record: 'setting',
                    changes: { Use_Custom_Wording__c: !this.wordingOn },
                    original: { Use_Custom_Wording__c: f.value === true },
                    section: 'Email wording'
                });
            }
            const wasMailbox = this.reviewKind === 'mailbox';
            this.reviewOpen = false;
            if (!wasMailbox) this.toast('Saving', 'Salesforce is applying the change. This takes a few seconds.', 'info');
            await this.load(true);
            // mailbox changes are already applied (or failed): the first poll reports the result from the history
            this.startPolling(groupId);
        } catch (e) {
            this.toast('Not saved', this.message(e), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    get reviewTitle() {
        if (this.reviewKind === 'wordingSwitch') return this.wordingOn ? 'Go back to the built-in wording?' : 'Start using your wording?';
        if (this.reviewKind === 'mailbox') return 'Change the inbound mailbox?';
        return 'Please check your changes';
    }

    get reviewIsSwitch() { return this.reviewKind === 'wordingSwitch'; }
    get reviewIsMailbox() { return this.reviewKind === 'mailbox'; }
    get hasReviewWarnings() { return this.reviewWarnings.length > 0; }
    get confirmLabel() { return this.hasReviewWarnings ? 'I understand, save' : 'Save'; }

    // ------------------------------------------------------------------ overview

    get checks() {
        if (!this.config) return [];
        const order = { error: 0, warning: 1, ok: 2 };
        return [...this.config.checks]
            .sort((a, b) => order[a.level] - order[b.level])
            .map((c, i) => ({
                ...c,
                key: 'c' + i,
                icon: c.level === 'ok' ? 'utility:success' : c.level === 'warning' ? 'utility:warning' : 'utility:error',
                variant: c.level === 'ok' ? 'success' : c.level === 'warning' ? 'warning' : 'error',
                cls: 'check check_' + c.level,
                fixHere: !!c.section && c.level !== 'ok',
                fixLabel: 'Open ' + ((SECTIONS.find((s) => s.name === c.section) || {}).label || '')
            }));
    }

    get problemCount() {
        return this.config ? this.config.checks.filter((c) => c.level !== 'ok').length : 0;
    }

    get overallText() {
        if (!this.config) return '';
        const errors = this.config.checks.filter((c) => c.level === 'error').length;
        const warnings = this.config.checks.filter((c) => c.level === 'warning').length;
        if (errors) return errors + ' problem' + (errors > 1 ? 's' : '') + ' need attention';
        if (warnings) return 'Working, ' + warnings + ' thing' + (warnings > 1 ? 's' : '') + ' to look at';
        return 'Everything is working';
    }

    get overallClass() {
        if (!this.config) return 'status-pill';
        const errors = this.config.checks.some((c) => c.level === 'error');
        const warnings = this.config.checks.some((c) => c.level === 'warning');
        return 'status-pill ' + (errors ? 'status-pill_error' : warnings ? 'status-pill_warning' : 'status-pill_ok');
    }

    get inboundAddress() {
        const a = this.config && this.config.mailbox && this.config.mailbox.addresses;
        return a && a.length ? a[0].address : null;
    }

    copyAddress() {
        const text = this.inboundAddress;
        if (!text) return;
        const done = () => this.toast('Copied', 'The inbound email address is on your clipboard.', 'success');
        if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(text).then(done).catch(() => this.toast('Copy this address', text, 'info', 'sticky'));
        } else {
            this.toast('Copy this address', text, 'info', 'sticky');
        }
    }

    /** Opens a Setup page in a new browser tab (Lightning navigation; window.open is blocked by Lightning security). */
    openSetup(e) {
        const url = e.currentTarget.dataset.url;
        if (!url) return;
        // an absolute address makes Lightning open it in a new tab (Salesforce redirects it to the Setup domain)
        const absolute = url.startsWith('http') ? url : window.location.origin + url;
        this[NavigationMixin.Navigate]({ type: 'standard__webPage', attributes: { url: absolute } });
    }

    // ------------------------------------------------------------------ retry job

    get job() { return (this.config && this.config.retryJob) || {}; }
    get jobScheduled() { return this.job.scheduled === true; }
    get jobNeedsNewTime() { return this.jobScheduled && this.job.cron !== this.job.wantedCron; }
    get jobStatusText() {
        if (!this.jobScheduled) return 'Not running';
        return 'Running every hour' + (this.jobNeedsNewTime ? ' (old time, see below)' : '');
    }
    get jobStatusClass() { return 'status-pill ' + (this.jobScheduled ? 'status-pill_ok' : 'status-pill_error'); }
    get jobButtonsDisabled() { return this.readOnly || this.saving; }

    async jobAction(e) {
        const action = e.currentTarget.dataset.action;
        const ask = {
            stop: 'Stop the hourly retry job? Failed files will not be retried and late replies will not be sent until it is started again.',
            start: 'Start the hourly retry job?',
            reschedule: 'Restart the hourly job at the minute set in "Hourly job runs at minute"?'
        }[action];
        // eslint-disable-next-line no-alert
        if (!window.confirm(ask)) return;
        this.saving = true;
        try {
            await retryJob({ action });
            this.toast('Done', action === 'stop' ? 'The retry job is stopped.' : 'The retry job is running.', 'success');
            await this.load(true);
        } catch (err) {
            this.toast('Not done', this.message(err), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    // ------------------------------------------------------------------ preview

    async loadPreview() {
        this.previewLoading = true;
        try {
            const p = await getPreview();
            this.previewSubject = p.subject;
            this.previewHtml = p.html;
            this.renderPreview();
        } catch (e) {
            this.previewHtml = undefined;
            this.toast('Preview not available', this.message(e), 'warning');
        } finally {
            this.previewLoading = false;
        }
    }

    renderedCallback() {
        this.renderPreview();
    }

    renderPreview() {
        const box = this.template.querySelector('.preview-body');
        if (box && this.previewHtml && box.dataset.html !== this.previewHtml) {
            // eslint-disable-next-line @lwc/lwc/no-inner-html
            box.innerHTML = this.previewHtml;
            box.dataset.html = this.previewHtml;
        }
    }

    async sendTest() {
        this.saving = true;
        try {
            const to = await sendTestToMe();
            this.toast('Test email sent', 'A sample reply was sent to ' + to + '.', 'success');
        } catch (e) {
            this.toast('Not sent', this.message(e), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    // ------------------------------------------------------------------ wording

    get wordingSwitchField() {
        return this.config && this.config.fields.find((f) => f.apiName === 'Use_Custom_Wording__c');
    }

    get wordingOn() {
        const f = this.wordingSwitchField;
        return f && f.value === true;
    }

    get wordingStatus() {
        return this.wordingOn ? 'Your wording is in use' : 'The built-in wording is in use';
    }

    get wordingSwitchLabel() {
        return this.wordingOn ? 'Go back to the built-in wording' : 'Start using my wording';
    }

    get wordingSwitchVariant() {
        return this.wordingOn ? 'neutral' : 'brand';
    }

    askWordingSwitch() {
        this.reviewKind = 'wordingSwitch';
        this.reviewWarnings = [];
        this.reviewRows = [{
            key: 'sw',
            label: 'Email wording',
            before: this.wordingOn ? 'My wording' : 'Built-in wording',
            after: this.wordingOn ? 'Built-in wording' : 'My wording'
        }];
        this.reviewOpen = true;
    }

    placeholderMap(m) {
        const map = [];
        (m.placeholders || '').split(';').forEach((p) => {
            const [token, label] = p.split('=');
            if (token && label) map.push({ token: token.trim(), label: label.trim() });
        });
        return map;
    }

    toFriendly(text, m) {
        let out = text || '';
        this.placeholderMap(m).forEach((p) => { out = out.split(p.token).join('[' + p.label + ']'); });
        return out;
    }

    fromFriendly(text, m) {
        let out = text || '';
        this.placeholderMap(m).forEach((p) => { out = out.split('[' + p.label + ']').join(p.token); });
        return out;
    }

    effectiveText(m) {
        return m.customText && m.customText.trim() ? m.customText : m.defaultText;
    }

    messageDraft(m) {
        return Object.prototype.hasOwnProperty.call(this.msgDrafts, m.key) ? this.msgDrafts[m.key] : this.toFriendly(this.effectiveText(m), m);
    }

    messageChanged(m) {
        if (!Object.prototype.hasOwnProperty.call(this.msgDrafts, m.key)) return false;
        return this.fromFriendly(this.msgDrafts[m.key], m).trim() !== (this.effectiveText(m) || '').trim();
    }

    get changedMessages() {
        return this.config ? this.config.messages.filter((m) => this.messageChanged(m)) : [];
    }

    get messageSaveDisabled() {
        return this.changedMessages.length === 0 || this.saving || this.applying || this.readOnly;
    }

    get messageGroups() {
        if (!this.config) return [];
        const groups = [];
        const byName = {};
        this.config.messages.forEach((m) => {
            if (!byName[m.groupName]) {
                byName[m.groupName] = { name: m.groupName, items: [], changed: 0, custom: 0 };
                groups.push(byName[m.groupName]);
            }
            const draft = this.messageDraft(m);
            const changed = this.messageChanged(m);
            const custom = !!(m.customText && m.customText.trim());
            const g = byName[m.groupName];
            if (changed) g.changed++;
            if (custom) g.custom++;
            g.items.push({
                key: m.key,
                situation: m.situation,
                draft,
                changed,
                custom,
                chips: this.placeholderMap(m).map((p) => ({ key: m.key + p.token, label: '[' + p.label + ']', msgKey: m.key })),
                hasChips: this.placeholderMap(m).length > 0,
                builtIn: this.toFriendly(m.defaultText, m),
                showBuiltIn: custom || changed,
                required: m.requiredText ? this.toFriendly(m.requiredText, m) : null,
                cls: 'message' + (changed ? ' message_changed' : ''),
                canReset: this.canEdit && (custom || changed),
                badge: changed ? 'Not saved' : custom ? 'Changed' : null
            });
        });
        return groups.map((g) => ({
            ...g,
            title: g.name + (g.changed ? ' · ' + g.changed + ' not saved' : g.custom ? ' · ' + g.custom + ' changed' : '')
        }));
    }

    handleMessage(e) {
        this.msgDrafts = { ...this.msgDrafts, [e.target.dataset.key]: e.target.value };
    }

    insertChip(e) {
        const key = e.currentTarget.dataset.msg;
        const label = e.currentTarget.dataset.label;
        const m = this.config.messages.find((x) => x.key === key);
        const current = this.messageDraft(m);
        this.msgDrafts = { ...this.msgDrafts, [key]: (current.endsWith(' ') || current === '' ? current : current + ' ') + label };
    }

    resetMessage(e) {
        const key = e.currentTarget.dataset.key;
        const m = this.config.messages.find((x) => x.key === key);
        this.msgDrafts = { ...this.msgDrafts, [key]: this.toFriendly(m.defaultText, m) };
    }

    cancelMessages() {
        this.msgDrafts = {};
    }

    reviewMessages() {
        const problems = [];
        this.changedMessages.forEach((m) => {
            const v = this.fromFriendly(this.msgDrafts[m.key], m).trim();
            if (!v) problems.push(`"${m.situation}" cannot be empty (use "Use built-in text" instead).`);
            if (m.requiredText && v && !v.includes(m.requiredText)) {
                problems.push(`"${m.situation}" must keep ${this.toFriendly(m.requiredText, m)}.`);
            }
            const unknown = (this.msgDrafts[m.key].match(/\[[^\]]+\]/g) || [])
                .filter((t) => !this.placeholderMap(m).some((p) => '[' + p.label + ']' === t));
            if (unknown.length) problems.push(`"${m.situation}": ${unknown.join(', ')} is not available here.`);
        });
        if (problems.length) {
            this.toast('Please check the wording', problems.join(' '), 'error', 'sticky');
            return;
        }
        this.reviewKind = 'messages';
        this.reviewWarnings = [];
        this.reviewRows = this.changedMessages.map((m) => ({
            key: m.key,
            label: m.situation,
            before: this.toFriendly(this.effectiveText(m), m),
            after: this.msgDrafts[m.key]
        }));
        this.reviewOpen = true;
    }

    // ------------------------------------------------------------------ mailbox

    get mailbox() { return (this.config && this.config.mailbox) || {}; }
    get mailboxAddresses() {
        return (this.mailbox.addresses || []).map((a, i) => ({
            ...a,
            key: 'a' + i,
            activeText: a.isActive ? 'Active' : 'Inactive',
            runAsText: (a.runAs || '-') + (a.runAsActive ? '' : ' (inactive user)')
        }));
    }
    /** Settings shown but not editable here, with the reason. */
    get mailboxFixedFacts() {
        const m = this.mailbox;
        if (!m.FunctionName) return [];
        return [
            { key: 'x1', label: 'Email service name', value: m.FunctionName, why: 'Fixed: the intake code is linked to it.' },
            { key: 'x2', label: 'Attachments accepted', value: m.AttachmentOption || '-', why: 'Must stay "All": resumes arrive as attachments.' }
        ];
    }
    get mailboxError() { return this.mailbox.error; }

    // connection (each admin connects their own user once)
    async checkConnection() {
        this.mailboxConnLoading = true;
        try {
            this.mailboxConn = await checkMailboxConnection();
        } catch (e) {
            this.mailboxConn = { connected: false, state: 'error', message: this.message(e) };
        } finally {
            this.mailboxConnLoading = false;
        }
    }
    get mbConnected() { return !!(this.mailboxConn && this.mailboxConn.connected); }
    get mbNotConnected() { return !!(this.mailboxConn && this.mailboxConn.state === 'not_connected'); }
    get mbNotSetUp() { return !!(this.mailboxConn && this.mailboxConn.state === 'not_set_up'); }
    get mbConnError() { return !!(this.mailboxConn && this.mailboxConn.state === 'error'); }
    get mbLocked() { return this.readOnly || !this.mbConnected || this.saving; }
    connectMyUser() {
        if (this.mailboxConn && this.mailboxConn.connectUrl) {
            this.openSetup({ currentTarget: { dataset: { url: this.mailboxConn.connectUrl } } });
        }
    }
    openCredentialSetup() {
        if (this.mailboxConn && this.mailboxConn.setupUrl) {
            this.openSetup({ currentTarget: { dataset: { url: this.mailboxConn.setupUrl } } });
        }
    }

    // editable mailbox fields
    mbOriginal(f) {
        if (f.kind === 'toggle') return f.value === true;
        if (f.value === null || f.value === undefined) return '';
        if (f.kind === 'senders') return String(f.value).split(/[,;\s]+/).filter((s) => s).join('\n');
        return String(f.value);
    }
    mbDraft(f) {
        return Object.prototype.hasOwnProperty.call(this.mbDrafts, f.apiName) ? this.mbDrafts[f.apiName] : this.mbOriginal(f);
    }
    mbNormal(f, v) {
        if (f.kind === 'toggle') return v === true || v === 'true' ? 'true' : 'false';
        if (f.kind === 'senders') return String(v || '').split(/[,;\r\n]+/).map((s) => s.trim().toLowerCase().replace(/^@/, '')).filter((s) => s).sort().join(',');
        return String(v === null || v === undefined ? '' : v).trim();
    }
    mbChanged(f) {
        if (!Object.prototype.hasOwnProperty.call(this.mbDrafts, f.apiName)) return false;
        return this.mbNormal(f, this.mbDrafts[f.apiName]) !== this.mbNormal(f, this.mbOriginal(f));
    }
    get mailboxFields() { return (this.config && this.config.mailboxFields) || []; }
    get hasMailboxFields() { return this.mailboxFields.length > 0; }
    get mailboxEditFields() {
        return this.mailboxFields.map((f) => {
            const v = this.mbDraft(f);
            const changed = this.mbChanged(f);
            return {
                ...f,
                key: 'mb|' + f.apiName,
                draft: v,
                toggleValue: v === true || v === 'true',
                changed,
                cardClass: 'field' + (changed ? ' field_changed' : ''),
                isToggle: f.kind === 'toggle',
                isSenders: f.kind === 'senders',
                isAction: f.kind === 'action',
                isEmail: f.kind === 'email',
                optionList: (f.options || []).map((o) => ({ label: o.label, value: o.value }))
            };
        });
    }
    get mailboxChanges() { return this.mailboxFields.filter((f) => this.mbChanged(f)); }
    get mailboxSaveDisabled() { return this.mailboxChanges.length === 0 || this.mbLocked; }
    handleMbToggle(e) { this.mbDrafts = { ...this.mbDrafts, [e.target.dataset.key]: e.target.checked }; }
    handleMbInput(e) { this.mbDrafts = { ...this.mbDrafts, [e.target.dataset.key]: e.target.value }; }
    cancelMailbox() { this.mbDrafts = {}; }
    mbShow(f, v) {
        if (f.kind === 'toggle') return v === true || v === 'true' ? 'On' : 'Off';
        if (v === '' || v === null || v === undefined) return '(empty)';
        if (f.kind === 'action') {
            const o = (f.options || []).find((p) => p.value === v);
            return o ? o.label : v;
        }
        if (f.kind === 'senders') return String(v).split(/[,;\r\n]+/).map((s) => s.trim()).filter((s) => s).join(', ');
        return String(v);
    }
    openMailboxReview() {
        const problems = [];
        const warnings = [];
        this.mailboxChanges.forEach((f) => {
            const v = this.mbDrafts[f.apiName];
            if (f.kind === 'senders' && !String(v || '').trim()) {
                problems.push(`"${f.label}" cannot be empty: that would let anyone send.`);
            }
            const on = v === true || v === 'true';
            if (f.warning && ((f.warnWhenOff && !on) || (f.warnWhenOn && on) || (!f.warnWhenOff && !f.warnWhenOn))) {
                warnings.push({ key: f.apiName, text: f.label + ': ' + f.warning });
            }
        });
        if (problems.length) {
            this.toast('Please check these values', problems.join(' '), 'error', 'sticky');
            return;
        }
        this.reviewKind = 'mailbox';
        this.reviewWarnings = warnings;
        this.reviewRows = this.mailboxChanges.map((f) => ({
            key: f.apiName,
            label: f.label,
            before: this.mbShow(f, this.mbOriginal(f)),
            after: this.mbShow(f, this.mbDrafts[f.apiName])
        }));
        this.reviewOpen = true;
    }
    get emailSetupUrl() { return '/lightning/setup/EmailToApexFunction/home'; }
    get owaSetupUrl() { return '/lightning/setup/OrgWideEmailAddresses/home'; }

    // ------------------------------------------------------------------ activity and history

    get activityTiles() {
        if (!this.config) return [];
        const counts = {};
        (this.config.activity || []).forEach((a) => { counts[a.status || 'Unknown'] = a.count; });
        const names = [...STATUS_ORDER.filter((s) => counts[s] !== undefined), ...Object.keys(counts).filter((s) => !STATUS_ORDER.includes(s))];
        return names.map((s) => ({ key: s, label: s, count: counts[s], cls: 'tile tile_' + s.replace(/\s/g, '').toLowerCase() }));
    }
    get hasActivity() { return this.activityTiles.length > 0; }
    get activityTotal() { return this.activityTiles.reduce((n, t) => n + t.count, 0); }

    get errorRows() {
        return ((this.config && this.config.errors) || []).map((e) => ({ ...e, key: e.id, url: '/' + e.id }));
    }
    get hasErrors() { return this.errorRows.length > 0; }

    get historyRows() {
        return ((this.config && this.config.history) || []).map((h) => ({
            id: h.Id,
            name: h.Name,
            when: h.CreatedDate,
            who: h.CreatedBy ? h.CreatedBy.Name : '',
            section: h.Section__c,
            setting: h.Setting__c,
            before: h.Old_Value__c,
            after: h.New_Value__c,
            status: h.Status__c,
            message: h.Result_Message__c,
            statusCls: 'badge badge_' + (h.Status__c || '').toLowerCase(),
            canRestore: this.canEdit && h.Status__c === 'Applied' && !!h.Setting_Key__c
                && (h.Setting_Key__c.indexOf('__c') > 0 || h.Setting_Key__c.indexOf('Mailbox.') === 0)
        }));
    }
    get hasHistory() { return this.historyRows.length > 0; }

    async restore(e) {
        const id = e.currentTarget.dataset.id;
        const row = this.historyRows.find((r) => r.id === id);
        // eslint-disable-next-line no-alert
        if (!window.confirm('Put back the old value of "' + row.setting + '"?\n\n' + (row.before || '(empty)'))) return;
        this.saving = true;
        try {
            const groupId = await restoreChange({ changeId: id });
            this.toast('Saving', 'The old value is being applied.', 'info');
            await this.load(true);
            this.startPolling(groupId);
        } catch (err) {
            this.toast('Not restored', this.message(err), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    refresh() {
        this.load(true);
        if (this.previewHtml) this.loadPreview();
        if (this.section === 'mailbox') this.checkConnection();
    }

    // ------------------------------------------------------------------ helpers

    message(e) {
        if (!e) return 'Unknown error.';
        if (e.body) {
            if (e.body.message) return e.body.message;
            if (Array.isArray(e.body) && e.body.length) return e.body.map((x) => x.message).join(' ');
            if (e.body.pageErrors && e.body.pageErrors.length) return e.body.pageErrors[0].message;
        }
        return e.message || String(e);
    }

    toast(title, message, variant, mode) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode: mode || 'dismissible' }));
    }
}