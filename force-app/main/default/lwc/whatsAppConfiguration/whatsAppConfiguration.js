import { LightningElement, track } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getConfig from '@salesforce/apex/WhatsAppConfigController.getConfig';
import getSubmissions from '@salesforce/apex/WhatsAppConfigController.getSubmissions';
import stopSubmission from '@salesforce/apex/WhatsAppConfigController.stopSubmission';
import getPreview from '@salesforce/apex/WhatsAppConfigController.getPreview';
import saveAll from '@salesforce/apex/WhatsAppConfigController.saveAll';
import restoreChange from '@salesforce/apex/WhatsAppConfigController.restoreChange';
import retryJob from '@salesforce/apex/WhatsAppConfigController.retryJob';
import updateUserPhone from '@salesforce/apex/WhatsAppConfigController.updateUserPhone';
import testMetaConnection from '@salesforce/apex/WhatsAppConfigController.testMetaConnection';
import verifyDraftMetaConnection from '@salesforce/apex/WhatsAppConfigController.verifyDraftMetaConnection';
import fetchWabaAccountDetails from '@salesforce/apex/WhatsAppConfigController.fetchWabaAccountDetails';
import inspectMetaToken from '@salesforce/apex/WhatsAppConfigController.inspectMetaToken';
import discoverMetaAssets from '@salesforce/apex/WhatsAppConfigController.discoverMetaAssets';
import checkAndSubscribeWaba from '@salesforce/apex/WhatsAppConfigController.checkAndSubscribeWaba';
import registerMetaWebhook from '@salesforce/apex/WhatsAppConfigController.registerMetaWebhook';
import startMetaOAuth from '@salesforce/apex/WhatsAppConfigController.startMetaOAuth';
import completeMetaOAuth from '@salesforce/apex/WhatsAppConfigController.completeMetaOAuth';
import saveCurrentAsProfile from '@salesforce/apex/WhatsAppConfigController.saveCurrentAsProfile';
import saveMetaProfile from '@salesforce/apex/WhatsAppConfigController.saveMetaProfile';
import activateMetaProfile from '@salesforce/apex/WhatsAppConfigController.activateMetaProfile';
import disconnectMetaAccount from '@salesforce/apex/WhatsAppConfigController.disconnectMetaAccount';
import sendTestWhatsApp from '@salesforce/apex/WhatsAppConfigController.sendTestWhatsApp';
import getReplyTemplates from '@salesforce/apex/WhatsAppConfigController.getReplyTemplates';
import seedDefaultReplyTemplates from '@salesforce/apex/WhatsAppConfigController.seedDefaultReplyTemplates';
import saveReplyTemplate from '@salesforce/apex/WhatsAppConfigController.saveReplyTemplate';
import toggleReplyTemplateActive from '@salesforce/apex/WhatsAppConfigController.toggleReplyTemplateActive';
import deleteReplyTemplate from '@salesforce/apex/WhatsAppConfigController.deleteReplyTemplate';

const SECTIONS = [
    { name: 'overview', label: 'Overview', icon: 'utility:home', help: 'Health of WhatsApp intake at a glance.' },
    { name: 'general', label: 'On / off', icon: 'utility:power', help: 'Switch WhatsApp ingestion or the shared AI pipeline on or off.' },
    { name: 'senders', label: 'Authorized senders', icon: 'utility:people', help: 'Restrict WhatsApp intake to internal users and manage their registered mobile numbers.' },
    { name: 'files', label: 'Files and message text', icon: 'utility:file', help: 'Supported formats, max file size, and minimum WhatsApp text length.' },
    { name: 'retry', label: 'Automatic retries', icon: 'utility:refresh', help: 'Hourly automatic retry settings for temporary AI or download failures.' },
    { name: 'replies', label: 'Reply to the sender', icon: 'utility:chat', help: 'Control immediate receipt and final confirmation messages sent on WhatsApp.' },
    { name: 'wording', label: 'Reply wording', icon: 'utility:edit', help: 'Customize WhatsApp receipt, summary, footer, and restricted-sender messages.' },
    { name: 'connection', label: 'Facebook / Meta account', icon: 'utility:connected_apps', help: 'Switch or update the active Facebook / Meta WhatsApp Business account, API tokens, and webhook verification.' },
    { name: 'activity', label: 'Activity', icon: 'utility:chart', help: 'All WhatsApp submissions (page wise), status issues, and recent errors.' },
    { name: 'history', label: 'Change history', icon: 'utility:clock', help: 'Audit log of configuration changes with Restore.' }
];
const SETTING_SECTIONS = ['general', 'senders', 'files', 'retry', 'replies', 'wording', 'connection'];
const STATUS_ORDER = ['Completed', 'Duplicate', 'Rejected', 'Failed', 'Queued', 'New'];
const PAGE_SIZE_OPTIONS = [
    { label: '15 per page', value: '15' },
    { label: '25 per page', value: '25' },
    { label: '50 per page', value: '50' }
];

export default class WhatsAppConfiguration extends NavigationMixin(LightningElement) {
    @track config;
    @track drafts = {};         // key (record|apiName) -> draft value
    @track clearedSecrets = {}; // key -> true if user explicitly cleared a secret override
    @track userDrafts = {};     // userId -> mobilePhone string
    section = 'overview';
    loading = true;
    saving = false;
    connectionBusy = false;
    error;
    showAdvanced = false;
    reviewOpen = false;
    @track reviewRows = [];
    preview;
    previewLoading = false;
    userSearch = '';
    testPhone = '';
    connectionTestResult;
    pingResult;
    pollTimer;
    pollCount = 0;
    pendingGroup;
    pendingWebhookSync;
    @track submissionPage;
    subPageNumber = 1;
    subPageSize = 15;
    subStatusFilter = 'All';
    submissionsLoading = false;
    accountModalOpen = false;
    @track accountForm = {};
    editingProfileDevName = null;
    saveAsProfileFlag = true;
    modalVerifyBusy = false;
    modalVerifyResult;
    @track wabaPhones = [];
    @track discoveredWabas = [];
    tokenInspectResult;
    webhookActionResult;
    saveSnapshotOpen = false;
    snapshotLabel = '';
    snapshotNotes = '';
    oauthPollTimer;
    oauthNonce;
    oauthPopup;
    @track replyTemplates = [];
    @track templateCatalog = [];
    templatesLoading = false;
    templateCategoryFilter = 'All';
    templateSearch = '';
    templateModalOpen = false;
    @track templateForm = {};
    @track templateButtonDrafts = [];
    templateCustomKeyMode = false;

    connectedCallback() {
        this.load();
    }

    disconnectedCallback() {
        this.stopPolling();
        this.stopOAuthPolling();
    }

    // ---------------------------------------------------------------- loading

    async load(keepDrafts) {
        this.loading = !this.config;
        try {
            const data = await getConfig();
            this.config = data;
            if (this.subPageNumber === 1 && this.subStatusFilter === 'All' && this.subPageSize === 15) {
                this.submissionPage = data.submissionsPage;
            } else {
                await this.fetchSubmissions(this.subPageNumber, this.subPageSize, this.subStatusFilter);
            }
            this.error = undefined;
            if (!this.testPhone && data.myPhone) {
                this.testPhone = data.myPhone;
            }
            if (!keepDrafts) {
                this.drafts = {};
                this.clearedSecrets = {};
                this.userDrafts = {};
            }
            if (data.applying) this.startPolling();
            else this.stopPolling();
        } catch (e) {
            this.error = this.message(e);
        } finally {
            this.loading = false;
        }
    }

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

    async afterApplied(rows) {
        this.pendingGroup = undefined;
        const failed = (rows || []).filter((h) => h.Status__c === 'Failed');
        const syncReq = this.pendingWebhookSync;
        this.pendingWebhookSync = undefined;

        if (failed.length) {
            this.toast('Some changes could not be applied', failed[0].Result_Message__c || 'See Change history for details.', 'error', 'sticky');
        } else if (syncReq) {
            await this.runPostSaveWebhookSync(syncReq);
        } else {
            this.toast('Changes applied', 'Your WhatsApp settings are now live.', 'success');
        }
        this.drafts = {};
        this.clearedSecrets = {};
        if (this.preview) this.loadPreview();
    }

    async runPostSaveWebhookSync(syncReq) {
        this.connectionBusy = true;
        try {
            const hookRes = await registerMetaWebhook({
                appId: syncReq.appId || '',
                appSecret: syncReq.appSecret || '',
                callbackUrl: this.webhookUrl || '',
                verifyToken: syncReq.verifyToken || '',
                apiVersion: syncReq.apiVersion || ''
            });
            const subRes = syncReq.wabaId
                ? await checkAndSubscribeWaba({
                    wabaId: syncReq.wabaId,
                    accessToken: '',
                    apiVersion: syncReq.apiVersion || '',
                    subscribeNow: true
                })
                : { ok: false, error: 'Missing WABA ID' };

            if (hookRes.ok && subRes.ok) {
                this.webhookActionResult = {
                    ok: true,
                    text: 'Meta credentials saved, Webhook URL registered, and WABA subscribed automatically.'
                };
                this.toast('Meta App Connected!', 'All Meta details captured, Webhook registered, and WABA subscribed.', 'success');
            } else {
                const detail = (!hookRes.ok ? hookRes.error : subRes.error) || 'Partial webhook registration.';
                this.webhookActionResult = {
                    ok: false,
                    text: `Credentials saved, but automatic webhook setup returned: ${detail}`
                };
                this.toast('Credentials saved — check Webhook setup', detail, 'warning', 'sticky');
            }
        } catch (e) {
            this.webhookActionResult = { ok: false, text: this.message(e) };
            this.toast('Credentials saved — webhook setup warning', this.message(e), 'warning', 'sticky');
        } finally {
            this.connectionBusy = false;
        }
    }

    // ---------------------------------------------------------------- navigation

    get navItems() {
        return SECTIONS.map((s) => ({
            ...s,
            cls: 'nav-item' + (s.name === this.section ? ' nav-item_active' : '')
        }));
    }

    get currentSection() {
        return SECTIONS.find((s) => s.name === this.section);
    }

    handleNav(event) {
        const name = event.currentTarget.dataset.name;
        if (this.hasUnsaved && SETTING_SECTIONS.includes(this.section) && name !== this.section) {
            this.toast('Unsaved changes', 'Save or cancel your changes, or they will remain drafted until you leave the tab.', 'warning');
        }
        this.section = name;
        if (name === 'wording') {
            this.loadTemplates();
        }
        if ((name === 'replies' || name === 'wording') && !this.preview) {
            this.loadPreview();
        }
    }

    goTo(event) {
        const next = event.currentTarget.dataset.name;
        this.section = next;
        if (next === 'wording') {
            this.loadTemplates();
            if (!this.preview) this.loadPreview();
        }
    }

    get isOverview() { return this.section === 'overview'; }
    get isSettingsSection() { return SETTING_SECTIONS.includes(this.section); }
    get isSenders() { return this.section === 'senders'; }
    get isWording() { return this.section === 'wording'; }
    get isRetry() { return this.section === 'retry'; }
    get isConnection() { return this.section === 'connection'; }
    get isActivity() { return this.section === 'activity'; }
    get isHistory() { return this.section === 'history'; }
    get showPreviewPanel() { return this.section === 'replies' || this.section === 'wording'; }

    get canEdit() { return this.config && this.config.canEdit; }
    get readOnly() { return !this.canEdit; }
    get applying() { return this.config && this.config.applying; }
    get displayNumber() { return (this.config && this.config.displayPhoneNumber) || '(not connected)'; }
    get webhookUrl() { return this.config && this.config.webhookUrl; }

    // ---------------------------------------------------------------- header & overview

    get overallClass() {
        if (!this.config) return 'status-pill';
        const hasErr = (this.config.checks || []).some((c) => c.level === 'error');
        const hasWarn = (this.config.checks || []).some((c) => c.level === 'warning');
        return 'status-pill ' + (hasErr ? 'status-pill_error' : hasWarn ? 'status-pill_warning' : 'status-pill_ok');
    }

    get overallText() {
        if (!this.config) return '';
        const hasErr = (this.config.checks || []).some((c) => c.level === 'error');
        const hasWarn = (this.config.checks || []).some((c) => c.level === 'warning');
        return hasErr ? 'Action needed' : hasWarn ? 'Review warnings' : 'Ready';
    }

    get checks() {
        return (this.config?.checks || []).map((c, idx) => ({
            ...c,
            key: c.title + '-' + idx,
            cls: 'check check_' + c.level,
            icon: c.level === 'ok' ? 'utility:success' : c.level === 'warning' ? 'utility:warning' : 'utility:error',
            variant: c.level === 'ok' ? 'success' : c.level === 'warning' ? 'warning' : 'error'
        }));
    }

    refresh() {
        this.load(true);
    }

    copyNumber() {
        this.copyText(this.displayNumber, 'WhatsApp number copied');
    }

    copyWebhookUrl() {
        this.copyText(this.webhookUrl, 'Webhook URL copied');
    }

    copyText(val, label) {
        if (!val) return;
        if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(val).then(() => this.toast(label, val, 'success'));
        }
    }

    openSetup(event) {
        const url = event.currentTarget.dataset.url;
        if (url) this[NavigationMixin.Navigate]({ type: 'standard__webPage', attributes: { url } });
    }

    // ---------------------------------------------------------------- fields

    key(f) { return f.record + '|' + f.apiName; }

    originalValue(f) {
        if (f.kind === 'toggle') return f.value === true;
        if (f.kind === 'secret') return '';
        if (f.value === null || f.value === undefined) return '';
        if (f.kind === 'domains') return String(f.value).split(/[,;]+/).map((s) => s.trim()).filter((s) => s).join('\n');
        return String(f.value);
    }

    draftValue(f) {
        const k = this.key(f);
        return Object.prototype.hasOwnProperty.call(this.drafts, k) ? this.drafts[k] : this.originalValue(f);
    }

    isChanged(f) {
        const k = this.key(f);
        if (f.kind === 'secret') {
            if (this.clearedSecrets[k]) return true;
            return Object.prototype.hasOwnProperty.call(this.drafts, k) && String(this.drafts[k] || '').trim() !== '';
        }
        if (!Object.prototype.hasOwnProperty.call(this.drafts, k)) return false;
        return this.normal(f, this.drafts[k]) !== this.normal(f, this.originalValue(f));
    }

    normal(f, v) {
        if (f.kind === 'toggle') return v === true || v === 'true' ? 'true' : 'false';
        if (f.kind === 'choices' || f.kind === 'domains') {
            return String(v || '').split(/[,;\s]+/).map((s) => s.trim().toLowerCase()).filter((s) => s).sort().join(',');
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
        const k = this.key(f);
        const v = this.draftValue(f);
        const changed = this.isChanged(f);
        const blank = v === '' || v === null || v === undefined;
        let defaultHint;
        if (f.kind === 'secret') {
            defaultHint = this.clearedSecrets[k]
                ? 'Saved value will be cleared on save.'
                : f.defaultText;
        } else if (f.kind !== 'toggle' && f.defaultText) {
            defaultHint = blank ? 'Empty: built-in value used (' + f.defaultText + (f.unit ? ' ' + f.unit : '') + ').'
                : 'Built-in value: ' + f.defaultText + (f.unit ? ' ' + f.unit : '');
        }
        const opts = (f.options || []).map((o) => ({ label: o.label, value: o.value }));
        return {
            ...f,
            key: k,
            draft: v,
            toggleValue: v === true || v === 'true',
            choiceValue: f.kind === 'choices' ? String(v || '').split(/[,;]+/).map((s) => s.trim()).filter((s) => s) : [],
            optionList: opts,
            changed,
            cardClass: 'field' + (changed ? ' field_changed' : ''),
            isToggle: f.kind === 'toggle',
            isNumber: f.kind === 'number',
            isText: f.kind === 'text',
            isSecret: f.kind === 'secret',
            isLongText: f.kind === 'longtext',
            isList: f.kind === 'domains',
            isChoices: f.kind === 'choices',
            secretPlaceholder: f.hasSecret ? 'Saved value present. Enter a new value to update...' : 'Enter new value (leave empty to keep existing)...',
            canClearSecret: this.canEdit && f.kind === 'secret' && f.hasSecret && !this.clearedSecrets[k],
            unitLabel: f.unit,
            defaultHint,
            canReset: this.canEdit && f.kind !== 'toggle' && f.kind !== 'choices' && f.kind !== 'secret' && !blank,
            minValue: f.min,
            maxValue: f.max,
            maxLength: (f.kind === 'text' || f.kind === 'longtext' || f.kind === 'secret') ? f.max : undefined
        };
    }

    handleToggle(event) {
        this.setDraft(event.currentTarget.dataset.key, event.detail.checked);
    }

    handleInput(event) {
        const k = event.currentTarget.dataset.key;
        if (this.clearedSecrets[k]) {
            const next = { ...this.clearedSecrets };
            delete next[k];
            this.clearedSecrets = next;
        }
        this.setDraft(k, event.detail.value);
    }

    handleChoices(event) {
        this.setDraft(event.currentTarget.dataset.key, (event.detail.value || []).join(','));
    }

    handleReset(event) {
        this.setDraft(event.currentTarget.dataset.key, '');
    }

    handleClearSecret(event) {
        const k = event.currentTarget.dataset.key;
        this.clearedSecrets = { ...this.clearedSecrets, [k]: true };
        this.setDraft(k, '');
    }

    insertPlaceholder(event) {
        const k = event.currentTarget.dataset.key;
        const token = event.currentTarget.dataset.token;
        const field = (this.config?.fields || []).find((f) => this.key(f) === k);
        const cur = field ? this.draftValue(field) : '';
        this.setDraft(k, cur ? cur + ' ' + token : token);
    }

    setDraft(k, val) {
        this.drafts = { ...this.drafts, [k]: val };
    }

    get sectionChangedFields() {
        return (this.config?.fields || []).filter((f) => f.section === this.section && this.isChanged(f));
    }

    get hasUnsaved() {
        return this.sectionChangedFields.length > 0;
    }

    get saveDisabled() {
        return this.readOnly || this.saving || this.applying || !this.hasUnsaved;
    }

    cancelSection() {
        const next = { ...this.drafts };
        const nextClear = { ...this.clearedSecrets };
        for (const f of this.config?.fields || []) {
            if (f.section === this.section) {
                const k = this.key(f);
                delete next[k];
                delete nextClear[k];
            }
        }
        this.drafts = next;
        this.clearedSecrets = nextClear;
    }

    // ---------------------------------------------------------------- review & save

    openReview() {
        const changed = this.sectionChangedFields;
        if (changed.length === 0) return;
        this.reviewRows = changed.map((f) => ({
            key: this.key(f),
            label: f.label,
            before: this.formatReview(f, this.originalValue(f), true),
            after: this.formatReview(f, this.draftValue(f), false)
        }));
        this.reviewOpen = true;
    }

    formatReview(f, val, isBefore) {
        if (f.kind === 'toggle') return val === true || val === 'true' ? 'On' : 'Off';
        if (f.kind === 'secret') {
            if (isBefore) return f.hasSecret ? 'Saved value' : '(built-in default)';
            return this.clearedSecrets[this.key(f)] ? '(Cleared — use default)' : '****' + String(val || '').trim().slice(-4);
        }
        return val === '' || val === null || val === undefined ? '(built-in)' : String(val);
    }

    closeReview() {
        this.reviewOpen = false;
    }

    async confirmReview() {
        const changed = this.sectionChangedFields;
        if (changed.length === 0) return;
        const waChanges = {};
        const settingChanges = {};
        const waOriginal = {};
        const settingOriginal = {};

        for (const f of changed) {
            const k = this.key(f);
            const rawDraft = this.draftValue(f);
            const val = (f.kind === 'secret' && this.clearedSecrets[k]) ? '' : rawDraft;
            if (f.record === 'whatsapp') {
                waChanges[f.apiName] = val;
                if (f.kind !== 'secret') waOriginal[f.apiName] = f.value;
            } else {
                settingChanges[f.apiName] = val;
                settingOriginal[f.apiName] = f.value;
            }
        }

        this.saving = true;
        try {
            const groupId = await saveAll({
                waChanges: Object.keys(waChanges).length ? waChanges : null,
                settingChanges: Object.keys(settingChanges).length ? settingChanges : null,
                waOriginal,
                settingOriginal,
                section: this.currentSection.label
            });
            this.reviewOpen = false;
            this.toast('Applying changes...', 'Salesforce is deploying your configuration update.', 'info');
            await this.load(true);
            this.startPolling(groupId);
        } catch (e) {
            this.toast('Could not save', this.message(e), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    // ---------------------------------------------------------------- user phone directory

    get filteredUsers() {
        const q = (this.userSearch || '').trim().toLowerCase();
        return (this.config?.users || [])
            .filter((u) => !q || u.name.toLowerCase().includes(q) || u.email.toLowerCase().includes(q)
                || (u.mobilePhone && u.mobilePhone.toLowerCase().includes(q)))
            .map((u) => {
                const draftMobile = Object.prototype.hasOwnProperty.call(this.userDrafts, u.id)
                    ? this.userDrafts[u.id]
                    : (u.mobilePhone || '');
                const dirty = draftMobile.trim() !== (u.mobilePhone || '').trim();
                const badgeClass = 'badge ' + (u.status === 'Ready' ? 'badge_ready' : u.status === 'Duplicate' ? 'badge_duplicate' : 'badge_missing');
                return { ...u, draftMobile, dirty, badgeClass };
            });
    }

    handleUserSearch(event) {
        this.userSearch = event.detail.value;
    }

    handleUserPhoneInput(event) {
        const id = event.currentTarget.dataset.id;
        this.userDrafts = { ...this.userDrafts, [id]: event.detail.value };
    }

    async saveUserPhone(event) {
        const id = event.currentTarget.dataset.id;
        const val = this.userDrafts[id];
        this.saving = true;
        try {
            await updateUserPhone({ userId: id, mobilePhone: val });
            const next = { ...this.userDrafts };
            delete next[id];
            this.userDrafts = next;
            this.toast('User updated', 'WhatsApp mobile number saved.', 'success');
            await this.load(true);
        } catch (e) {
            this.toast('Could not update user', this.message(e), 'error');
        } finally {
            this.saving = false;
        }
    }

    // ---------------------------------------------------------------- connection diagnostics & preview

    get connectionAccountLabel() { return this.config?.connectionInfo?.accountLabel || 'Not Connected'; }
    get connectionAppId() { return this.config?.connectionInfo?.appId || '(not set)'; }
    get connectionWabaId() { return this.config?.connectionInfo?.wabaId || '(not set)'; }
    get connectionApiVersion() { return this.config?.connectionInfo?.apiVersion || '(auto)'; }
    get connectionVerifyToken() { return this.config?.connectionInfo?.verifyToken || '(not set)'; }
    get connectionPhoneId() { return this.config?.connectionInfo?.phoneId || '(not set)'; }
    get connectionPhoneIdSource() { return this.config?.connectionInfo?.phoneIdSource || ''; }
    get connectionTokenSource() { return this.config?.connectionInfo?.tokenSource || ''; }
    get connectionSecretSource() { return this.config?.connectionInfo?.secretSource || ''; }
    get connectionTokenPreview() { return this.config?.connectionInfo?.tokenPreview || '(blank)'; }
    get hasCustomAccountOverrides() { return this.config?.connectionInfo?.hasCustomAccount === true; }
    get connectionSiteSummary() {
        const ci = this.config?.connectionInfo || {};
        if (!ci.siteName) return 'Site "Whatsapp" not found';
        return `${ci.siteName} (${ci.siteStatus}) · Guest: ${ci.guestUserName || 'N/A'} · Guest PermSet: ${ci.hasGuestPerm ? 'Assigned' : 'Missing'}`;
    }
    get connectionRunnerSummary() {
        const ci = this.config?.connectionInfo || {};
        return ci.runnerFound ? ci.runnerName : 'Runner user not verified';
    }

    get connectionResultClass() { return 'notice ' + (this.connectionTestResult?.ok ? 'notice_ok' : 'notice_error'); }
    get connectionResultIcon() { return this.connectionTestResult?.ok ? 'utility:success' : 'utility:error'; }
    get connectionTestMessage() {
        const r = this.connectionTestResult;
        if (!r) return '';
        return r.ok
            ? `Connected to Meta Graph API${r.apiVersion ? ' (' + r.apiVersion + ')' : ''} · Phone: ${r.displayPhoneNumber || r.phoneId} · Verified Name: ${r.verifiedName || 'N/A'}`
            : `Connection failed (HTTP ${r.statusCode}): ${r.error}`;
    }

    get modalVerifyResultClass() { return 'notice ' + (this.modalVerifyResult?.ok ? 'notice_ok' : 'notice_error'); }
    get modalVerifyResultIcon() { return this.modalVerifyResult?.ok ? 'utility:success' : 'utility:error'; }
    get modalVerifyMessage() {
        const r = this.modalVerifyResult;
        if (!r) return '';
        if (r.customText) return r.customText;
        return r.ok
            ? `Verified with Meta${r.apiVersion ? ' (' + r.apiVersion + ')' : ''} · Verified Name: ${r.verifiedName || 'N/A'} · Display Number: ${r.displayPhoneNumber || r.phoneId}`
            : `Verification failed (HTTP ${r.statusCode}): ${r.error}`;
    }

    get pingResultClass() { return 'notice ' + (this.pingResult?.ok ? 'notice_ok' : 'notice_error'); }
    get pingResultIcon() { return this.pingResult?.ok ? 'utility:success' : 'utility:error'; }
    get pingResultMessage() {
        const r = this.pingResult;
        if (!r) return '';
        return r.ok
            ? `Test message delivered cleanly by Meta API (HTTP ${r.statusCode}).`
            : `Meta rejected message (HTTP ${r.statusCode}): ${r.error}`;
    }

    copyVerifyToken() {
        this.copyText(this.connectionVerifyToken, 'Verify Token copied');
    }

    get oauthRedirectUri() { return this.config?.oauthRedirectUri || ''; }
    get savedProfiles() { return this.config?.profiles || []; }
    get hasSavedProfiles() { return this.savedProfiles.length > 0; }
    get activeProfileLabel() { return this.config?.activeProfile || ''; }
    get hasDiscoveredWabas() { return this.discoveredWabas && this.discoveredWabas.length > 0; }

    get tokenInspectClass() {
        const ok = this.tokenInspectResult?.ok && this.tokenInspectResult?.isValid;
        return 'notice ' + (ok ? 'notice_ok' : 'notice_error');
    }
    get tokenInspectIcon() {
        return (this.tokenInspectResult?.ok && this.tokenInspectResult?.isValid) ? 'utility:success' : 'utility:warning';
    }
    get tokenInspectSummary() {
        const t = this.tokenInspectResult;
        if (!t) return '';
        if (!t.ok) return `Could not inspect token (HTTP ${t.statusCode}): ${t.error}`;
        if (!t.isValid) return `Token is invalid or expired! (${t.tokenType || 'TOKEN'} · App ${t.appId || 'N/A'})`;
        const scopes = (t.scopes || []).join(', ') || 'none listed';
        return `Valid ${t.tokenType || ''} token · Expires: ${t.expiresLabel} · App: ${t.application || t.appId || 'N/A'} · Scopes: ${scopes}`;
    }

    get webhookActionClass() { return 'notice ' + (this.webhookActionResult?.ok ? 'notice_ok' : 'notice_error'); }
    get webhookActionIcon() { return this.webhookActionResult?.ok ? 'utility:success' : 'utility:error'; }

    copyOAuthRedirectUri() {
        this.copyText(this.oauthRedirectUri, 'OAuth Redirect URI copied');
    }

    fieldRawValue(apiName) {
        const f = (this.config?.fields || []).find((x) => x.record === 'whatsapp' && x.apiName === apiName);
        return f ? (f.value ?? '') : '';
    }

    openMetaPortal(event) {
        const target = event.currentTarget.dataset.portal;
        const appId = String((this.accountModalOpen ? this.accountForm.Meta_App_Id__c : this.config?.connectionInfo?.appId) || '').trim();
        let url = 'https://developers.facebook.com/apps/';
        if (target === 'devPortal') {
            url = appId ? `https://developers.facebook.com/apps/${encodeURIComponent(appId)}/whatsapp-business/wa-dev-console/` : 'https://developers.facebook.com/apps/';
        } else if (target === 'appBasic') {
            url = appId ? `https://developers.facebook.com/apps/${encodeURIComponent(appId)}/settings/basic/` : 'https://developers.facebook.com/apps/';
        } else if (target === 'appWebhook') {
            url = appId ? `https://developers.facebook.com/apps/${encodeURIComponent(appId)}/whatsapp-business/wa-settings/` : 'https://developers.facebook.com/apps/';
        } else if (target === 'bizUsers') {
            url = 'https://business.facebook.com/settings/system-users';
        } else if (target === 'bizWaba') {
            url = 'https://business.facebook.com/settings/whatsapp-business-accounts';
        }
        window.open(url, '_blank', 'noopener,noreferrer');
    }

    // ---- Saved Multi-Account Profiles ----

    toggleSaveSnapshot() {
        this.saveSnapshotOpen = !this.saveSnapshotOpen;
        if (this.saveSnapshotOpen && !this.snapshotLabel) {
            this.snapshotLabel = this.connectionAccountLabel !== 'Not Connected' ? this.connectionAccountLabel : '';
        }
    }
    handleSnapshotLabelChange(event) { this.snapshotLabel = event.detail.value; }
    handleSnapshotNotesChange(event) { this.snapshotNotes = event.detail.value; }

    async handleSaveCurrentSnapshot() {
        if (!String(this.snapshotLabel || '').trim()) {
            this.toast('Profile name needed', 'Enter a short name like Sandbox Test or Production.', 'warning');
            return;
        }
        this.saving = true;
        try {
            const groupId = await saveCurrentAsProfile({
                profileLabel: this.snapshotLabel,
                notes: this.snapshotNotes
            });
            this.saveSnapshotOpen = false;
            this.snapshotNotes = '';
            this.toast('Saving profile...', 'Saving the active Meta account so you can switch back anytime.', 'info');
            await this.load(false);
            this.startPolling(groupId);
        } catch (e) {
            this.toast('Could not save profile', this.message(e), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    async handleActivateProfile(event) {
        const developerName = event.currentTarget.dataset.dev;
        this.saving = true;
        try {
            const groupId = await activateMetaProfile({ developerName });
            this.toast('Switching Meta account...', 'Applying saved Facebook / Meta profile.', 'info');
            await this.load(false);
            this.startPolling(groupId);
        } catch (e) {
            this.toast('Could not switch profile', this.message(e), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    openEditProfileModal(event) {
        const dev = event.currentTarget.dataset.dev;
        const prof = this.savedProfiles.find((p) => p.developerName === dev);
        if (!prof || this.readOnly || this.applying) return;
        this.editingProfileDevName = prof.developerName;
        this.saveAsProfileFlag = true;
        this.modalVerifyResult = undefined;
        this.wabaPhones = [];
        this.discoveredWabas = [];
        this.accountForm = {
            Account_Label__c: prof.accountName || prof.label,
            Meta_App_Id__c: prof.appId || '',
            Display_Phone_Number__c: prof.displayPhoneNumber || '',
            WABA_Id__c: prof.wabaId || '',
            Phone_Number_Id__c: prof.phoneId || '',
            Access_Token__c: '',
            App_Secret__c: '',
            Verify_Token__c: prof.verifyToken || '',
            Graph_API_Version__c: prof.apiVersion || '',
            Notes__c: prof.notes || ''
        };
        this.accountModalOpen = true;
    }

    openAccountModal() {
        if (this.readOnly || this.applying) return;
        this.editingProfileDevName = null;
        this.saveAsProfileFlag = true;
        this.modalVerifyResult = undefined;
        this.wabaPhones = [];
        this.discoveredWabas = [];
        this.accountForm = {
            Account_Label__c: '',
            Meta_App_Id__c: '',
            Display_Phone_Number__c: '',
            WABA_Id__c: '',
            Phone_Number_Id__c: '',
            Access_Token__c: '',
            App_Secret__c: '',
            Verify_Token__c: '',
            Graph_API_Version__c: '',
            Notes__c: ''
        };
        this.accountModalOpen = true;
    }

    closeAccountModal() {
        this.accountModalOpen = false;
        this.editingProfileDevName = null;
        this.modalVerifyResult = undefined;
        this.wabaPhones = [];
        this.discoveredWabas = [];
        this.stopOAuthPolling();
    }

    get hasWabaPhones() { return this.wabaPhones && this.wabaPhones.length > 0; }
    get modalTitle() { return this.editingProfileDevName ? 'Edit & Activate Saved Meta Profile' : 'Switch / Add Facebook Meta Account'; }
    get modalSaveLabel() { return this.saveAsProfileFlag ? 'Save Profile & Switch' : 'Save & Switch Account'; }

    handleSaveAsProfileToggle(event) {
        this.saveAsProfileFlag = event.detail.checked;
    }

    handleAccountFieldChange(event) {
        const field = event.currentTarget.dataset.field;
        this.accountForm = { ...this.accountForm, [field]: event.detail.value };
    }

    // ---- Option A: In-Salesforce Graph API Inspector, Asset Discovery & Webhook Setup ----

    async handleInspectCurrentToken() {
        this.connectionBusy = true;
        try {
            this.tokenInspectResult = await inspectMetaToken({
                accessToken: '',
                appId: '',
                appSecret: '',
                apiVersion: ''
            });
        } catch (e) {
            this.tokenInspectResult = { ok: false, statusCode: 0, error: this.message(e) };
        } finally {
            this.connectionBusy = false;
        }
    }

    async handleRegisterWebhookInMeta() {
        this.connectionBusy = true;
        try {
            const res = await registerMetaWebhook({
                appId: '',
                appSecret: '',
                callbackUrl: this.webhookUrl,
                verifyToken: this.connectionVerifyToken,
                apiVersion: ''
            });
            this.webhookActionResult = res.ok
                ? { ok: true, text: `Webhook registered in Meta (HTTP ${res.statusCode}) for Callback URL and subscribed to "messages".` }
                : { ok: false, text: `Could not register Webhook in Meta (HTTP ${res.statusCode}): ${res.error}` };
        } catch (e) {
            this.webhookActionResult = { ok: false, text: this.message(e) };
        } finally {
            this.connectionBusy = false;
        }
    }

    async handleSubscribeWabaInMeta() {
        this.connectionBusy = true;
        try {
            const res = await checkAndSubscribeWaba({
                wabaId: '',
                accessToken: '',
                apiVersion: '',
                subscribeNow: true
            });
            this.webhookActionResult = res.ok
                ? { ok: true, text: `Meta App is subscribed to WABA webhooks (HTTP ${res.statusCode}).` }
                : { ok: false, text: `Could not subscribe WABA in Meta (HTTP ${res.statusCode}): ${res.error}` };
        } catch (e) {
            this.webhookActionResult = { ok: false, text: this.message(e) };
        } finally {
            this.connectionBusy = false;
        }
    }

    formatDiscoveredWabas(rawWabas) {
        const wabas = (rawWabas || []).map((w) => ({
            ...w,
            phones: (w.phoneNumbers || []).map((p) => ({
                ...p,
                wabaId: w.id,
                wabaName: w.name,
                chipLabel: `${w.name || w.id} -> ${p.displayPhoneNumber || p.id}${p.verifiedName ? ' (' + p.verifiedName + ')' : ''}`
            }))
        }));
        const flatPhones = [];
        for (const w of wabas) flatPhones.push(...w.phones);
        return {
            wabas,
            flatPhones: flatPhones.map((fp) => ({ ...fp, label: fp.chipLabel }))
        };
    }

    async handleVerifyAndFetchInModal() {
        this.modalVerifyBusy = true;
        this.wabaPhones = [];
        this.discoveredWabas = [];
        try {
            const phoneId = String(this.accountForm.Phone_Number_Id__c || '').trim();
            const wabaId = String(this.accountForm.WABA_Id__c || '').trim();
            const appId = String(this.accountForm.Meta_App_Id__c || '').trim();
            const tok = String(this.accountForm.Access_Token__c || '').trim();
            const ver = String(this.accountForm.Graph_API_Version__c || '').trim();

            if (phoneId && tok) {
                const res = await verifyDraftMetaConnection({ phoneId, accessToken: tok, apiVersion: ver, appId });
                this.modalVerifyResult = res;
                if (res.ok) {
                    const updated = { ...this.accountForm };
                    if (res.displayPhoneNumber) updated.Display_Phone_Number__c = res.displayPhoneNumber;
                    if (res.apiVersion && !String(updated.Graph_API_Version__c || '').trim()) {
                        updated.Graph_API_Version__c = res.apiVersion;
                    }
                    if (res.verifiedName && !String(updated.Account_Label__c || '').trim()) {
                        updated.Account_Label__c = res.verifiedName;
                    }
                    this.accountForm = updated;
                }
                return;
            }

            if (wabaId) {
                const res = await fetchWabaAccountDetails({ wabaId, accessToken: tok, apiVersion: ver });
                if (!res.ok) {
                    this.modalVerifyResult = { ok: false, statusCode: res.statusCode, error: res.error || 'Could not load WABA details from Meta.' };
                    return;
                }
                const list = (res.phoneNumbers || []).map((p) => ({
                    ...p,
                    wabaId: res.wabaId,
                    wabaName: res.wabaName,
                    label: `${p.displayPhoneNumber || p.id}${p.verifiedName ? ' · ' + p.verifiedName : ''}`
                }));
                this.wabaPhones = list;
                const updated = { ...this.accountForm };
                if (res.apiVersion && !String(updated.Graph_API_Version__c || '').trim()) {
                    updated.Graph_API_Version__c = res.apiVersion;
                }
                if (list.length === 1) {
                    updated.Phone_Number_Id__c = list[0].id;
                    if (list[0].displayPhoneNumber) updated.Display_Phone_Number__c = list[0].displayPhoneNumber;
                    if ((list[0].verifiedName || res.wabaName) && !String(updated.Account_Label__c || '').trim()) {
                        updated.Account_Label__c = list[0].verifiedName || res.wabaName;
                    }
                } else if (res.wabaName && !String(updated.Account_Label__c || '').trim()) {
                    updated.Account_Label__c = res.wabaName;
                }
                this.accountForm = updated;
                this.modalVerifyResult = {
                    ok: true,
                    statusCode: res.statusCode,
                    apiVersion: res.apiVersion,
                    customText: list.length === 1
                        ? `Verified with Meta${res.apiVersion ? ' (' + res.apiVersion + ')' : ''} · Display Number: ${list[0].displayPhoneNumber || list[0].id} · Account Name: ${updated.Account_Label__c || 'N/A'}`
                        : `Connected to Meta${res.apiVersion ? ' (' + res.apiVersion + ')' : ''} · Found ${list.length} phone number(s) — pick one below`
                };
                return;
            }

            const res = await discoverMetaAssets({ accessToken: tok, apiVersion: ver });
            if (!res.ok) {
                this.modalVerifyResult = { ok: false, statusCode: res.statusCode, error: res.error || 'Could not list Meta Business / WABA accounts.' };
                return;
            }
            const { wabas, flatPhones } = this.formatDiscoveredWabas(res.wabas);
            this.discoveredWabas = wabas;
            this.wabaPhones = flatPhones;
            const updated = { ...this.accountForm };
            if (res.apiVersion && !String(updated.Graph_API_Version__c || '').trim()) {
                updated.Graph_API_Version__c = res.apiVersion;
            }
            if (flatPhones.length === 1) {
                const only = flatPhones[0];
                if (only.wabaId) updated.WABA_Id__c = only.wabaId;
                updated.Phone_Number_Id__c = only.id;
                if (only.displayPhoneNumber) updated.Display_Phone_Number__c = only.displayPhoneNumber;
                if ((only.verifiedName || only.wabaName) && !String(updated.Account_Label__c || '').trim()) {
                    updated.Account_Label__c = only.verifiedName || only.wabaName;
                }
            }
            this.accountForm = updated;
            this.modalVerifyResult = {
                ok: true,
                statusCode: res.statusCode,
                apiVersion: res.apiVersion,
                customText: `Connected to Meta Graph API${res.apiVersion ? ' (' + res.apiVersion + ')' : ''} · Found ${wabas.length} WABA(s) · ${flatPhones.length} phone number(s) discovered`
            };
        } catch (e) {
            this.modalVerifyResult = { ok: false, statusCode: 0, error: this.message(e) };
        } finally {
            this.modalVerifyBusy = false;
        }
    }

    // ---- Facebook Login inside Salesforce ----

    stopOAuthPolling() {
        if (this.oauthPollTimer) {
            clearInterval(this.oauthPollTimer);
            this.oauthPollTimer = undefined;
        }
    }

    handleMainCardFacebookLogin() {
        const ci = this.config?.connectionInfo || {};
        if (!ci.appId || !ci.hasSecret) {
            this.openAccountModal();
            this.toast('Enter Meta App ID & Secret', 'Enter the Meta App ID and App Secret from developers.facebook.com, then click Login with Facebook.', 'info');
            return;
        }
        this.handleFacebookOAuthLogin();
    }

    async handleFacebookOAuthLogin() {
        const useModal = this.accountModalOpen;
        const appId = useModal ? this.accountForm.Meta_App_Id__c : '';
        const secret = useModal ? this.accountForm.App_Secret__c : '';
        const ver = useModal ? this.accountForm.Graph_API_Version__c : '';
        this.connectionBusy = true;
        this.modalVerifyBusy = true;
        try {
            const res = await startMetaOAuth({ appId, appSecretDraft: secret, apiVersion: ver });
            this.oauthNonce = res.nonce;
            this.oauthPopup = window.open(res.authUrl, 'MetaOAuthPopup', 'width=620,height=720');
            if (!this.oauthPopup) {
                this.toast('Popup blocked', 'Allow popups for Salesforce in your browser, then try Login with Facebook again.', 'warning', 'sticky');
                return;
            }
            this.stopOAuthPolling();
            this.oauthClosedGrace = false;
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            this.oauthPollTimer = setInterval(() => this.checkOAuthCompletion(), 1200);
        } catch (e) {
            this.toast('Facebook OAuth setup needed', this.message(e), 'error', 'sticky');
        } finally {
            this.connectionBusy = false;
            this.modalVerifyBusy = false;
        }
    }

    async checkOAuthCompletion() {
        if (!this.oauthNonce) {
            this.stopOAuthPolling();
            return;
        }
        try {
            const res = await completeMetaOAuth({ nonce: this.oauthNonce });
            if (res.pending) {
                if (this.oauthPopup && this.oauthPopup.closed) {
                    if (this.oauthClosedGrace) {
                        this.stopOAuthPolling();
                    } else {
                        this.oauthClosedGrace = true;
                    }
                }
                return;
            }
            this.stopOAuthPolling();
            this.oauthNonce = undefined;
            if (!res.ok) {
                this.toast('Facebook login failed', res.error || 'OAuth did not complete.', 'error', 'sticky');
                return;
            }

            const { wabas, flatPhones } = this.formatDiscoveredWabas(res.assets?.wabas);
            this.discoveredWabas = wabas;
            this.wabaPhones = flatPhones;

            const baseForm = this.accountModalOpen ? { ...this.accountForm } : {
                Account_Label__c: '',
                Meta_App_Id__c: '',
                Display_Phone_Number__c: '',
                WABA_Id__c: '',
                Phone_Number_Id__c: '',
                Access_Token__c: '',
                App_Secret__c: '',
                Verify_Token__c: '',
                Graph_API_Version__c: '',
                Notes__c: ''
            };

            const nextForm = {
                ...baseForm,
                Meta_App_Id__c: res.appId || baseForm.Meta_App_Id__c,
                Access_Token__c: res.accessToken,
                Graph_API_Version__c: res.apiVersion || baseForm.Graph_API_Version__c,
                Verify_Token__c: baseForm.Verify_Token__c || res.suggestedVerifyToken || ''
            };

            if (flatPhones.length === 1) {
                const only = flatPhones[0];
                nextForm.WABA_Id__c = only.wabaId || nextForm.WABA_Id__c;
                nextForm.Phone_Number_Id__c = only.id || nextForm.Phone_Number_Id__c;
                nextForm.Display_Phone_Number__c = only.displayPhoneNumber || nextForm.Display_Phone_Number__c;
                if (!String(nextForm.Account_Label__c || '').trim()) {
                    nextForm.Account_Label__c = only.verifiedName || only.wabaName || res.appName || 'WhatsApp Business';
                }
                this.accountForm = nextForm;
                if (this.canEdit) {
                    await this.autoSaveConnectedAccount();
                    return;
                }
            } else if (!String(nextForm.Account_Label__c || '').trim() && res.appName) {
                nextForm.Account_Label__c = res.appName;
            }

            this.accountForm = nextForm;
            if (!this.accountModalOpen) {
                this.saveAsProfileFlag = true;
                this.accountModalOpen = true;
            }

            if (flatPhones.length > 1) {
                this.modalVerifyResult = {
                    ok: true,
                    apiVersion: res.apiVersion,
                    customText: `Connected to Meta Graph API${res.apiVersion ? ' (' + res.apiVersion + ')' : ''} · Found ${wabas.length} WABA(s) · ${flatPhones.length} phone numbers found — pick one below and Save.`
                };
                this.toast('Facebook connected!', 'Select the WhatsApp phone number you want to activate.', 'success');
            } else {
                const assetErr = res.assets?.error || 'No WABAs or WhatsApp phone numbers returned by Meta for this login.';
                this.modalVerifyResult = { ok: false, statusCode: res.assets?.statusCode || 0, error: assetErr };
                this.toast('OAuth token received', assetErr, 'warning', 'sticky');
            }
        } catch (e) {
            this.stopOAuthPolling();
            this.toast('OAuth completion error', this.message(e), 'error');
        }
    }

    async autoSaveConnectedAccount() {
        this.saving = true;
        try {
            const groupId = await saveMetaProfile({
                developerName: this.editingProfileDevName,
                profileData: {
                    ...this.accountForm,
                    Account_Name__c: this.accountForm.Account_Label__c
                },
                activateNow: true
            });
            this.pendingWebhookSync = {
                appId: this.accountForm.Meta_App_Id__c || '',
                appSecret: this.accountForm.App_Secret__c || '',
                apiVersion: this.accountForm.Graph_API_Version__c || '',
                verifyToken: this.accountForm.Verify_Token__c || '',
                wabaId: this.accountForm.WABA_Id__c || ''
            };
            this.accountModalOpen = false;
            this.editingProfileDevName = null;
            this.modalVerifyResult = undefined;
            this.toast('Facebook connected — saving into Salesforce...', 'Captured App ID, Token, WABA, Phone ID, and Graph API version. Registering webhook automatically next.', 'info');
            await this.load(false);
            this.startPolling(groupId);
        } catch (e) {
            if (!this.accountModalOpen) this.accountModalOpen = true;
            this.toast('Could not auto-save connected Meta account', this.message(e), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    handleSelectWabaPhone(event) {
        const phoneId = event.currentTarget.dataset.id;
        const match = (this.wabaPhones || []).find((p) => p.id === phoneId);
        if (!match) return;
        const updated = { ...this.accountForm, Phone_Number_Id__c: match.id };
        if (match.wabaId) updated.WABA_Id__c = match.wabaId;
        if (match.displayPhoneNumber) updated.Display_Phone_Number__c = match.displayPhoneNumber;
        if ((match.verifiedName || match.wabaName) && !String(updated.Account_Label__c || '').trim()) {
            updated.Account_Label__c = match.verifiedName || match.wabaName;
        }
        this.accountForm = updated;
    }

    async saveAccountModal() {
        if (this.saveAsProfileFlag) {
            const label = String(this.accountForm.Account_Label__c || '').trim();
            if (!label) {
                this.toast('Account Name required', 'Enter an Account Name so this profile can be saved to switch back anytime.', 'warning');
                return;
            }
            this.saving = true;
            try {
                const groupId = await saveMetaProfile({
                    developerName: this.editingProfileDevName,
                    profileData: {
                        ...this.accountForm,
                        Account_Name__c: label
                    },
                    activateNow: true
                });
                if (this.accountForm.Meta_App_Id__c && this.accountForm.WABA_Id__c && (this.accountForm.App_Secret__c || this.config?.connectionInfo?.hasSecret)) {
                    this.pendingWebhookSync = {
                        appId: this.accountForm.Meta_App_Id__c || '',
                        appSecret: this.accountForm.App_Secret__c || '',
                        apiVersion: this.accountForm.Graph_API_Version__c || '',
                        verifyToken: this.accountForm.Verify_Token__c || '',
                        wabaId: this.accountForm.WABA_Id__c || ''
                    };
                }
                this.accountModalOpen = false;
                this.editingProfileDevName = null;
                this.modalVerifyResult = undefined;
                this.toast('Saving & activating profile...', 'Deploying your Meta profile and switching WhatsApp to it.', 'info');
                await this.load(false);
                this.startPolling(groupId);
            } catch (e) {
                this.toast('Could not save profile', this.message(e), 'error', 'sticky');
            } finally {
                this.saving = false;
            }
            return;
        }

        const waChanges = {};
        const waOriginal = {};
        const nonSecretKeys = ['Account_Label__c', 'Meta_App_Id__c', 'Display_Phone_Number__c', 'WABA_Id__c', 'Phone_Number_Id__c', 'Verify_Token__c', 'Graph_API_Version__c'];

        for (const k of nonSecretKeys) {
            const nextVal = String(this.accountForm[k] ?? '').trim();
            const origVal = String(this.fieldRawValue(k) ?? '').trim();
            const effectiveOrig = k === 'Graph_API_Version__c' && !origVal ? '' : origVal;
            const effectiveNext = k === 'Graph_API_Version__c' && nextVal === 'v20.0' && !origVal ? '' : nextVal;
            if (effectiveNext !== effectiveOrig) {
                waChanges[k] = effectiveNext;
                waOriginal[k] = this.fieldRawValue(k);
            }
        }
        if (String(this.accountForm.Access_Token__c || '').trim() !== '') {
            waChanges.Access_Token__c = String(this.accountForm.Access_Token__c).trim();
        }
        if (String(this.accountForm.App_Secret__c || '').trim() !== '') {
            waChanges.App_Secret__c = String(this.accountForm.App_Secret__c).trim();
        }

        if (Object.keys(waChanges).length === 0) {
            this.toast('Nothing changed', 'Update at least one Facebook / Meta account field before saving.', 'info');
            return;
        }

        this.saving = true;
        try {
            const groupId = await saveAll({
                waChanges,
                settingChanges: null,
                waOriginal,
                settingOriginal: {},
                section: 'Facebook / Meta account'
            });
            this.accountModalOpen = false;
            this.modalVerifyResult = undefined;
            this.toast('Switching Meta account...', 'Salesforce is deploying your Facebook / Meta account update.', 'info');
            await this.load(false);
            this.startPolling(groupId);
        } catch (e) {
            this.toast('Could not update Meta account', this.message(e), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    async verifyInlineDrafts() {
        const draftPhoneId = Object.prototype.hasOwnProperty.call(this.drafts, 'whatsapp|Phone_Number_Id__c')
            ? this.drafts['whatsapp|Phone_Number_Id__c']
            : '';
        const draftToken = Object.prototype.hasOwnProperty.call(this.drafts, 'whatsapp|Access_Token__c')
            ? this.drafts['whatsapp|Access_Token__c']
            : '';
        const draftVer = Object.prototype.hasOwnProperty.call(this.drafts, 'whatsapp|Graph_API_Version__c')
            ? this.drafts['whatsapp|Graph_API_Version__c']
            : '';
        const draftAppId = Object.prototype.hasOwnProperty.call(this.drafts, 'whatsapp|Meta_App_Id__c')
            ? this.drafts['whatsapp|Meta_App_Id__c']
            : '';
        this.connectionBusy = true;
        try {
            const res = await verifyDraftMetaConnection({
                phoneId: draftPhoneId,
                accessToken: draftToken,
                apiVersion: draftVer,
                appId: draftAppId
            });
            this.connectionTestResult = res;
            if (res.ok && res.displayPhoneNumber) {
                this.toast('Meta credentials verified', `Verified "${res.verifiedName || 'Account'}" (${res.displayPhoneNumber}).`, 'success');
            }
        } catch (e) {
            this.connectionTestResult = { ok: false, statusCode: 0, error: this.message(e) };
        } finally {
            this.connectionBusy = false;
        }
    }

    async handleResetToCustomLabels() {
        this.saving = true;
        try {
            const groupId = await disconnectMetaAccount();
            this.connectionTestResult = undefined;
            this.tokenInspectResult = undefined;
            this.webhookActionResult = undefined;
            this.toast('Disconnecting Meta account...', 'Clearing saved Meta credentials.', 'info');
            await this.load(false);
            this.startPolling(groupId);
        } catch (e) {
            this.toast('Could not disconnect account', this.message(e), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    handleTestPhoneChange(event) {
        this.testPhone = event.detail.value;
    }

    async handleTestConnection() {
        this.connectionBusy = true;
        try {
            this.connectionTestResult = await testMetaConnection();
        } catch (e) {
            this.connectionTestResult = { ok: false, statusCode: 0, error: this.message(e) };
        } finally {
            this.connectionBusy = false;
        }
    }

    async handleSendTest() {
        this.connectionBusy = true;
        try {
            this.pingResult = await sendTestWhatsApp({ toPhone: this.testPhone });
        } catch (e) {
            this.pingResult = { ok: false, statusCode: 0, error: this.message(e) };
        } finally {
            this.connectionBusy = false;
        }
    }

    async handleSendTestToMe() {
        const target = this.config?.myPhone;
        if (!target) {
            this.toast('No phone number on your User', 'Add your MobilePhone under Authorized senders first, or test from Facebook / Meta account.', 'warning');
            return;
        }
        this.connectionBusy = true;
        try {
            const res = await sendTestWhatsApp({ toPhone: target });
            if (res.ok) {
                this.toast('Test message sent', 'Delivered to ' + target + '.', 'success');
            } else {
                this.toast('Meta API rejected message', res.error || 'HTTP ' + res.statusCode, 'error', 'sticky');
            }
        } catch (e) {
            this.toast('Failed to send test', this.message(e), 'error');
        } finally {
            this.connectionBusy = false;
        }
    }

    async loadPreview() {
        this.previewLoading = true;
        try {
            this.preview = await getPreview();
        } catch (e) {
            this.toast('Preview failed', this.message(e), 'error');
        } finally {
            this.previewLoading = false;
        }
    }

    get previewWelcomeButtons() {
        const fallback = ['Resume', 'Job Description', 'Content Text'];
        const raw = this.preview?.welcomeButtonsJson;
        if (!raw) return fallback;
        try {
            const parsed = JSON.parse(raw);
            if (Array.isArray(parsed) && parsed.length > 0) {
                return parsed.map((b) => b.title).filter((t) => t);
            }
        } catch (ignore) {}
        return fallback;
    }

    // ---------------------------------------------------------------- Dynamic Reply Templates

    async loadTemplates() {
        this.templatesLoading = true;
        try {
            const res = await getReplyTemplates();
            this.replyTemplates = res?.templates || [];
            this.templateCatalog = res?.catalog || [];
        } catch (e) {
            this.toast('Could not load reply templates', this.message(e), 'error');
        } finally {
            this.templatesLoading = false;
        }
    }

    async handleSeedTemplates() {
        this.templatesLoading = true;
        try {
            const res = await seedDefaultReplyTemplates();
            this.replyTemplates = res?.templates || [];
            this.templateCatalog = res?.catalog || [];
            this.toast('Built-in templates loaded', 'You can now edit, clone, or activate any template below.', 'success');
        } catch (e) {
            this.toast('Could not load built-in templates', this.message(e), 'error');
        } finally {
            this.templatesLoading = false;
        }
    }

    get hasReplyTemplates() {
        return (this.replyTemplates || []).length > 0;
    }

    get templateCategoryChips() {
        const cats = ['All', 'Welcome', 'Receipts', 'Follow-ups', 'Updates & Closing', 'Validation & Delete', 'Summary & Security'];
        const counts = { All: (this.replyTemplates || []).length };
        const catByKey = {};
        for (const item of this.templateCatalog || []) {
            catByKey[item.eventKey] = item.category;
        }
        for (const t of this.replyTemplates || []) {
            const c = catByKey[t.eventKey] || 'Custom';
            counts[c] = (counts[c] || 0) + 1;
            if (!cats.includes(c)) cats.push(c);
        }
        return cats
            .filter((c) => c === 'All' || (counts[c] || 0) > 0 || ['Welcome', 'Receipts', 'Follow-ups', 'Updates & Closing', 'Validation & Delete', 'Summary & Security'].includes(c))
            .map((c) => ({
                value: c,
                label: `${c} (${counts[c] || 0})`,
                cls: 'filter-chip' + (this.templateCategoryFilter === c ? ' filter-chip_active' : '')
            }));
    }

    get filteredReplyTemplates() {
        const catByKey = {};
        const labelByKey = {};
        for (const item of this.templateCatalog || []) {
            catByKey[item.eventKey] = item.category;
            labelByKey[item.eventKey] = item.label;
        }
        const q = (this.templateSearch || '').trim().toLowerCase();
        return (this.replyTemplates || [])
            .map((t) => {
                let btnTitles = [];
                if (t.buttonsJson) {
                    try {
                        const arr = JSON.parse(t.buttonsJson);
                        if (Array.isArray(arr)) btnTitles = arr.map((b) => b.title).filter((x) => x);
                    } catch (ignore) {}
                }
                const category = catByKey[t.eventKey] || 'Custom';
                return {
                    ...t,
                    category,
                    eventLabel: labelByKey[t.eventKey] || t.eventKey,
                    statusLabel: t.isActive ? 'Active' : 'Saved',
                    statusCls: 'badge ' + (t.isActive ? 'badge_applied' : 'badge_unsaved'),
                    toggleLabel: t.isActive ? 'Deactivate' : 'Activate',
                    toggleVariant: t.isActive ? 'neutral' : 'brand-outline',
                    btnTitles,
                    hasButtons: btnTitles.length > 0
                };
            })
            .filter((t) => this.templateCategoryFilter === 'All' || t.category === this.templateCategoryFilter)
            .filter((t) => !q || (t.name || '').toLowerCase().includes(q)
                || (t.eventLabel || '').toLowerCase().includes(q)
                || (t.eventKey || '').toLowerCase().includes(q)
                || (t.bodyText || '').toLowerCase().includes(q));
    }

    get hasFilteredReplyTemplates() {
        return this.filteredReplyTemplates.length > 0;
    }

    handleTemplateCategoryClick(event) {
        this.templateCategoryFilter = event.currentTarget.dataset.cat || 'All';
    }

    handleTemplateSearch(event) {
        this.templateSearch = event.detail.value || '';
    }

    get templateEventOptions() {
        const opts = (this.templateCatalog || []).map((c) => ({
            label: `${c.category}: ${c.label}`,
            value: c.eventKey
        }));
        opts.push({ label: 'Custom / Other Event Key', value: '__CUSTOM__' });
        return opts;
    }

    get selectedTemplateCatalogItem() {
        return (this.templateCatalog || []).find((c) => c.eventKey === this.templateForm.eventKey) || null;
    }

    get selectedTemplateTokens() {
        return this.selectedTemplateCatalogItem?.tokens || [];
    }

    get hasSelectedTemplateTokens() {
        return this.selectedTemplateTokens.length > 0;
    }

    get hasTemplateButtonDrafts() {
        return (this.templateButtonDrafts || []).length > 0;
    }

    get canAddTemplateButton() {
        return (this.templateButtonDrafts || []).length < 3;
    }

    get templateModalTitle() {
        return this.templateForm.id ? 'Edit Reply Template' : 'New Reply Template';
    }

    get templateLivePreview() {
        const body = this.templateForm.bodyText || '';
        const samples = {
            '{0}': 'Priya',
            '{senderName}': 'Priya',
            '{fileName}': 'Priya_Resume.pdf',
            '{candidateName}': 'Priya Sharma',
            '{link}': 'https://your-org.my.salesforce.com/001000000000001AAA',
            '{missingFields}': 'LinkedIn URL',
            '{askLine}': 'By the way, I didn\'t catch their *LinkedIn URL* — if you happen to have it, just reply here and I\'ll add it for you.',
            '{updatedFields}': 'LinkedIn URL',
            '{actionSummary}': 'Got it — I\'ve added *LinkedIn URL* to *Priya Sharma*\'s profile: https://your-org.my.salesforce.com/001000000000001AAA',
            '{completionNote}': 'Everything is complete now. Send another resume or job description anytime!',
            '{opportunityName}': 'Salesforce Architect - Acme Cloud',
            '{requestedType}': 'Resume',
            '{detectedType}': 'Job Description',
            '{recordLabel}': 'Job Description: *QA Testing Engineer*'
        };
        let out = body;
        for (const [tok, val] of Object.entries(samples)) {
            out = out.split(tok).join(val);
        }
        return out;
    }

    openNewTemplateModal() {
        const defaultInfo = (this.templateCatalog || [])[0] || {
            eventKey: 'RECEIPT_DOC',
            defaultBody: '',
            defaultButtonsJson: null,
            description: ''
        };
        this.templateCustomKeyMode = false;
        this.templateForm = {
            id: null,
            name: '',
            eventKey: defaultInfo.eventKey,
            bodyText: defaultInfo.defaultBody || '',
            description: defaultInfo.description || '',
            isActive: true
        };
        this.loadButtonDraftsFromJson(defaultInfo.defaultButtonsJson);
        this.templateModalOpen = true;
    }

    openEditTemplateModal(event) {
        const id = event.currentTarget.dataset.id;
        const tpl = (this.replyTemplates || []).find((t) => t.id === id);
        if (!tpl) return;
        const known = (this.templateCatalog || []).some((c) => c.eventKey === tpl.eventKey);
        this.templateCustomKeyMode = !known;
        this.templateForm = {
            id: tpl.id,
            name: tpl.name || '',
            eventKey: tpl.eventKey || '',
            bodyText: tpl.bodyText || '',
            description: tpl.description || '',
            isActive: tpl.isActive === true
        };
        this.loadButtonDraftsFromJson(tpl.buttonsJson);
        this.templateModalOpen = true;
    }

    openCloneTemplateModal(event) {
        const id = event.currentTarget.dataset.id;
        const tpl = (this.replyTemplates || []).find((t) => t.id === id);
        if (!tpl) return;
        const known = (this.templateCatalog || []).some((c) => c.eventKey === tpl.eventKey);
        this.templateCustomKeyMode = !known;
        this.templateForm = {
            id: null,
            name: `${tpl.name || 'Template'} (Custom)`,
            eventKey: tpl.eventKey || '',
            bodyText: tpl.bodyText || '',
            description: tpl.description || '',
            isActive: false
        };
        this.loadButtonDraftsFromJson(tpl.buttonsJson);
        this.templateModalOpen = true;
    }

    closeTemplateModal() {
        this.templateModalOpen = false;
    }

    loadButtonDraftsFromJson(rawJson) {
        if (!rawJson) {
            this.templateButtonDrafts = [];
            return;
        }
        try {
            const parsed = JSON.parse(rawJson);
            if (Array.isArray(parsed)) {
                this.templateButtonDrafts = parsed.map((b, idx) => ({
                    key: `btn-${idx}-${b.id || idx}`,
                    id: b.id || '',
                    title: b.title || ''
                }));
                return;
            }
        } catch (ignore) {}
        this.templateButtonDrafts = [];
    }

    get templateEventComboValue() {
        return this.templateCustomKeyMode ? '__CUSTOM__' : (this.templateForm.eventKey || '');
    }

    handleTemplateEventChange(event) {
        const val = event.detail.value;
        if (val === '__CUSTOM__') {
            this.templateCustomKeyMode = true;
            this.templateForm = { ...this.templateForm, eventKey: '' };
            return;
        }
        this.templateCustomKeyMode = false;
        const info = (this.templateCatalog || []).find((c) => c.eventKey === val);
        const nextForm = { ...this.templateForm, eventKey: val };
        if (!this.templateForm.id) {
            nextForm.bodyText = info?.defaultBody || '';
            nextForm.description = info?.description || '';
            this.loadButtonDraftsFromJson(info?.defaultButtonsJson || null);
        } else if (info?.defaultButtonsJson && (this.templateButtonDrafts || []).length === 0) {
            this.loadButtonDraftsFromJson(info.defaultButtonsJson);
        }
        this.templateForm = nextForm;
    }

    handleTemplateInputChange(event) {
        const field = event.currentTarget.dataset.field;
        const val = event.target.type === 'checkbox' ? event.target.checked : event.detail.value;
        this.templateForm = { ...this.templateForm, [field]: val };
    }

    insertTemplateToken(event) {
        const token = event.currentTarget.dataset.token;
        if (!token) return;
        const cur = this.templateForm.bodyText || '';
        const sep = cur && !/\s$/.test(cur) ? ' ' : '';
        this.templateForm = { ...this.templateForm, bodyText: cur + sep + token };
    }

    handleTemplateButtonTitleChange(event) {
        const idx = parseInt(event.currentTarget.dataset.index, 10);
        const val = event.detail.value || '';
        this.templateButtonDrafts = (this.templateButtonDrafts || []).map((b, i) =>
            i === idx ? { ...b, title: val } : b
        );
    }

    handleTemplateButtonIdChange(event) {
        const idx = parseInt(event.currentTarget.dataset.index, 10);
        const val = event.detail.value || '';
        this.templateButtonDrafts = (this.templateButtonDrafts || []).map((b, i) =>
            i === idx ? { ...b, id: val } : b
        );
    }

    handleAddTemplateButton() {
        const cur = this.templateButtonDrafts || [];
        if (cur.length >= 3) return;
        this.templateButtonDrafts = [
            ...cur,
            { key: `btn-new-${Date.now()}`, id: `CUSTOM_BTN_${cur.length + 1}`, title: 'Button' }
        ];
    }

    handleRemoveTemplateButton(event) {
        const idx = parseInt(event.currentTarget.dataset.index, 10);
        this.templateButtonDrafts = (this.templateButtonDrafts || []).filter((_, i) => i !== idx);
    }

    async handleSaveTemplateModal() {
        const btns = (this.templateButtonDrafts || [])
            .map((b) => ({ id: (b.id || '').trim(), title: (b.title || '').trim() }))
            .filter((b) => b.id || b.title);
        const payload = {
            ...this.templateForm,
            buttonsJson: btns.length > 0 ? JSON.stringify(btns) : ''
        };
        this.saving = true;
        try {
            const res = await saveReplyTemplate({ templateJson: JSON.stringify(payload) });
            this.replyTemplates = res?.templates || [];
            this.templateCatalog = res?.catalog || [];
            this.templateModalOpen = false;
            this.toast('Template saved', `${this.templateForm.name} saved cleanly.`, 'success');
            await Promise.all([this.loadPreview(), this.load(true)]);
        } catch (e) {
            this.toast('Could not save template', this.message(e), 'error', 'sticky');
        } finally {
            this.saving = false;
        }
    }

    async handleToggleTemplateActive(event) {
        const id = event.currentTarget.dataset.id;
        const tpl = (this.replyTemplates || []).find((t) => t.id === id);
        if (!tpl) return;
        const nextActive = !tpl.isActive;
        this.templatesLoading = true;
        try {
            const res = await toggleReplyTemplateActive({ templateId: id, active: nextActive });
            this.replyTemplates = res?.templates || [];
            this.templateCatalog = res?.catalog || [];
            this.toast(
                nextActive ? 'Template activated' : 'Template deactivated',
                nextActive
                    ? `${tpl.name} is now live for ${tpl.eventKey}.`
                    : `${tpl.name} deactivated; built-in/custom wording fallback will apply.`,
                'success'
            );
            await Promise.all([this.loadPreview(), this.load(true)]);
        } catch (e) {
            this.toast('Could not update template status', this.message(e), 'error');
        } finally {
            this.templatesLoading = false;
        }
    }

    async handleDeleteTemplate(event) {
        const id = event.currentTarget.dataset.id;
        const tpl = (this.replyTemplates || []).find((t) => t.id === id);
        this.templatesLoading = true;
        try {
            const res = await deleteReplyTemplate({ templateId: id });
            this.replyTemplates = res?.templates || [];
            this.templateCatalog = res?.catalog || [];
            this.toast('Template deleted', `${tpl ? tpl.name : 'Template'} removed.`, 'success');
            await Promise.all([this.loadPreview(), this.load(true)]);
        } catch (e) {
            this.toast('Could not delete template', this.message(e), 'error');
        } finally {
            this.templatesLoading = false;
        }
    }

    // ---------------------------------------------------------------- retry job

    get job() { return this.config?.retryJob || {}; }
    get jobScheduled() { return this.job.scheduled === true; }
    get jobStatusClass() { return 'badge ' + (this.jobScheduled ? 'badge_applied' : 'badge_failed'); }
    get jobStatusText() { return this.jobScheduled ? (this.job.state || 'Scheduled') : 'Not scheduled'; }
    get jobNeedsNewTime() { return this.jobScheduled && this.job.cron !== this.job.wantedCron; }
    get jobButtonsDisabled() { return this.readOnly || this.saving || this.applying; }

    async jobAction(event) {
        const action = event.currentTarget.dataset.action;
        this.saving = true;
        try {
            const count = await retryJob({ action });
            const msg = action === 'runNow'
                ? `Retry job triggered (${count} WhatsApp/intake record(s) restarted).`
                : 'Retry schedule updated.';
            this.toast('Done', msg, 'success');
            await this.load(true);
        } catch (e) {
            this.toast('Retry action failed', this.message(e), 'error');
        } finally {
            this.saving = false;
        }
    }

    // ---------------------------------------------------------------- activity & history

    get activityTiles() {
        const map = {};
        for (const r of this.config?.activity || []) map[r.status] = r.count;
        return STATUS_ORDER
            .filter((s) => map[s] > 0)
            .map((s) => ({
                key: s,
                label: s,
                count: map[s],
                cls: 'tile tile_' + s.toLowerCase().replace(/\s+/g, '')
            }));
    }

    get hasActivity() { return this.activityTiles.length > 0; }
    get activityTotal() { return this.activityTiles.reduce((acc, t) => acc + t.count, 0); }

    get pageSizeOptions() { return PAGE_SIZE_OPTIONS; }
    get subPageSizeStr() { return String(this.subPageSize); }
    get currentSubmissionPage() { return this.submissionPage || this.config?.submissionsPage || {}; }
    get subTotalPages() { return this.currentSubmissionPage.totalPages || 1; }
    get submissionTotalCount() { return this.currentSubmissionPage.totalRecords || 0; }
    get isFirstPage() { return this.submissionsLoading || this.subPageNumber <= 1; }
    get isLastPage() { return this.submissionsLoading || this.subPageNumber >= this.subTotalPages; }

    get submissionRangeText() {
        const total = this.submissionTotalCount;
        if (total === 0) return 'Showing 0 results';
        const start = (this.subPageNumber - 1) * this.subPageSize + 1;
        const end = Math.min(start + this.submissionRows.length - 1, total);
        return `Showing ${start}-${end} of ${total}`;
    }

    get statusFilterChips() {
        const counts = this.currentSubmissionPage.statusCounts || {};
        const alwaysShow = ['All', 'Completed', 'Duplicate', 'Rejected', 'Failed'];
        const keys = ['All', ...STATUS_ORDER.filter((s) => alwaysShow.includes(s) || (counts[s] || 0) > 0)];
        return keys.map((k) => ({
            value: k,
            label: k,
            count: counts[k] || 0,
            cls: 'filter-chip' + (this.subStatusFilter === k ? ' filter-chip_active' : '')
        }));
    }

    async fetchSubmissions(pageNumber, pageSize, statusFilter) {
        this.submissionsLoading = true;
        try {
            const res = await getSubmissions({ pageNumber, pageSize, statusFilter });
            this.submissionPage = res;
            this.subPageNumber = res.pageNumber;
            this.subPageSize = res.pageSize;
            this.subStatusFilter = res.statusFilter;
        } catch (e) {
            this.toast('Could not load submissions', this.message(e), 'error');
        } finally {
            this.submissionsLoading = false;
        }
    }

    handleStatusFilterClick(event) {
        const nextStatus = event.currentTarget.dataset.status || 'All';
        if (nextStatus === this.subStatusFilter) return;
        this.fetchSubmissions(1, this.subPageSize, nextStatus);
    }

    handlePageSizeChange(event) {
        const nextSize = parseInt(event.detail.value, 10) || 15;
        this.fetchSubmissions(1, nextSize, this.subStatusFilter);
    }

    handlePrevPage() {
        if (this.subPageNumber > 1) this.fetchSubmissions(this.subPageNumber - 1, this.subPageSize, this.subStatusFilter);
    }

    handleNextPage() {
        if (this.subPageNumber < this.subTotalPages) this.fetchSubmissions(this.subPageNumber + 1, this.subPageSize, this.subStatusFilter);
    }

    get submissionRows() {
        const rows = this.currentSubmissionPage.rows || this.config?.recentSubmissions || [];
        return rows.map((s) => {
            const recId = s.accountId && s.detectedType === 'Resume' ? s.accountId : (s.opportunityId || s.accountId);
            const recLabel = s.accountId && s.detectedType === 'Resume'
                ? 'Candidate: ' + s.accountName
                : (s.opportunityId ? 'Opportunity: ' + s.opportunityName : (s.accountName || ''));
            const st = s.status || '';
            const statusClass = 'badge ' + (st === 'Completed' ? 'badge_applied'
                : st === 'Duplicate' ? 'badge_unsaved'
                : (st === 'Rejected' || st === 'Failed') ? 'badge_failed' : 'badge_applying');
            const sev = s.issueSeverity || 'pending';
            const issueClass = 'issue-title issue-title_' + sev;
            return {
                ...s,
                serviceUrl: '/' + s.id,
                recordUrl: recId ? '/' + recId : null,
                recordLabel: recLabel,
                statusClass,
                canStop: this.canEdit && (st === 'New' || st === 'Queued'),
                issueTitle: s.issueTitle || st,
                issueDetail: s.issueDetail || s.message || '',
                issueClass
            };
        });
    }
    get hasRecentSubmissions() { return this.submissionRows.length > 0; }

    async handleStopSubmission(event) {
        const serviceId = event.currentTarget.dataset.id;
        this.submissionsLoading = true;
        try {
            await stopSubmission({ serviceId });
            this.toast('Submission stopped', 'Marked as Rejected so it will not be processed.', 'success');
            await this.load(true);
            await this.fetchSubmissions(this.subPageNumber, this.subPageSize, this.subStatusFilter);
        } catch (e) {
            this.toast('Could not stop submission', this.message(e), 'error');
        } finally {
            this.submissionsLoading = false;
        }
    }

    get errorRows() {
        return (this.config?.errors || []).map((e) => ({
            ...e,
            key: e.id,
            url: '/' + e.id
        }));
    }
    get hasErrors() { return this.errorRows.length > 0; }

    get historyRows() {
        return (this.config?.history || []).map((h) => ({
            id: h.Id,
            when: h.CreatedDate,
            who: h.CreatedBy ? h.CreatedBy.Name : '',
            section: h.Section__c,
            setting: h.Setting__c,
            before: h.Old_Value__c,
            after: h.New_Value__c,
            status: h.Status__c,
            message: h.Result_Message__c,
            statusCls: 'badge ' + (h.Status__c === 'Applied' ? 'badge_applied' : h.Status__c === 'Failed' ? 'badge_failed' : 'badge_applying'),
            canRestore: this.canEdit && !this.applying && h.Status__c === 'Applied'
                && h.Setting_Key__c && h.Setting_Key__c.includes('__c')
                && !h.Setting_Key__c.endsWith('Access_Token__c') && !h.Setting_Key__c.endsWith('App_Secret__c')
        }));
    }
    get hasHistory() { return this.historyRows.length > 0; }

    async restore(event) {
        const changeId = event.currentTarget.dataset.id;
        this.saving = true;
        try {
            const groupId = await restoreChange({ changeId });
            this.toast('Restoring...', 'Salesforce is applying the previous value.', 'info');
            await this.load(true);
            this.startPolling(groupId);
        } catch (e) {
            this.toast('Could not restore', this.message(e), 'error');
        } finally {
            this.saving = false;
        }
    }

    // ---------------------------------------------------------------- utils

    message(e) {
        if (!e) return 'Unknown error';
        if (e.body && e.body.message) return e.body.message;
        if (Array.isArray(e.body) && e.body[0] && e.body[0].message) return e.body[0].message;
        return e.message || 'Unknown error';
    }

    toast(title, message, variant, mode) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode }));
    }
}