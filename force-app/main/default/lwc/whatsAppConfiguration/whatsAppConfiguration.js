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
import sendTestWhatsApp from '@salesforce/apex/WhatsAppConfigController.sendTestWhatsApp';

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

    afterApplied(rows) {
        this.pendingGroup = undefined;
        const failed = (rows || []).filter((h) => h.Status__c === 'Failed');
        if (failed.length) {
            this.toast('Some changes could not be applied', failed[0].Result_Message__c || 'See Change history for details.', 'error', 'sticky');
        } else {
            this.toast('Changes applied', 'Your WhatsApp settings are now live.', 'success');
        }
        this.drafts = {};
        this.clearedSecrets = {};
        if (this.preview) this.loadPreview();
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
        if ((name === 'replies' || name === 'wording') && !this.preview) {
            this.loadPreview();
        }
    }

    goTo(event) {
        this.section = event.currentTarget.dataset.name;
    }

    get isOverview() { return this.section === 'overview'; }
    get isSettingsSection() { return SETTING_SECTIONS.includes(this.section); }
    get isSenders() { return this.section === 'senders'; }
    get isRetry() { return this.section === 'retry'; }
    get isConnection() { return this.section === 'connection'; }
    get isActivity() { return this.section === 'activity'; }
    get isHistory() { return this.section === 'history'; }
    get showPreviewPanel() { return this.section === 'replies' || this.section === 'wording'; }

    get canEdit() { return this.config && this.config.canEdit; }
    get readOnly() { return !this.canEdit; }
    get applying() { return this.config && this.config.applying; }
    get displayNumber() { return this.config && this.config.displayPhoneNumber; }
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

    get connectionAccountLabel() { return this.config?.connectionInfo?.accountLabel || 'Default'; }
    get connectionAppId() { return this.config?.connectionInfo?.appId || '(not set)'; }
    get connectionWabaId() { return this.config?.connectionInfo?.wabaId || '(not set)'; }
    get connectionApiVersion() { return this.config?.connectionInfo?.apiVersion || 'v20.0'; }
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
            ? `Connected to Meta Graph API (${r.apiVersion || 'v20.0'}) · Phone: ${r.displayPhoneNumber || r.phoneId} · Verified Name: ${r.verifiedName || 'N/A'}`
            : `Connection failed (HTTP ${r.statusCode}): ${r.error}`;
    }

    get modalVerifyResultClass() { return 'notice ' + (this.modalVerifyResult?.ok ? 'notice_ok' : 'notice_error'); }
    get modalVerifyResultIcon() { return this.modalVerifyResult?.ok ? 'utility:success' : 'utility:error'; }
    get modalVerifyMessage() {
        const r = this.modalVerifyResult;
        if (!r) return '';
        return r.ok
            ? `Verified with Meta (${r.apiVersion || 'v20.0'}) · Verified Name: ${r.verifiedName || 'N/A'} · Display Number: ${r.displayPhoneNumber || r.phoneId} · Quality: ${r.qualityRating || 'N/A'}`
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

    // ---- Saved Multi-Account Profiles (1-Click Switch) ----

    toggleSaveSnapshot() {
        this.saveSnapshotOpen = !this.saveSnapshotOpen;
        if (this.saveSnapshotOpen && !this.snapshotLabel) {
            this.snapshotLabel = this.connectionAccountLabel !== 'Default' ? this.connectionAccountLabel : '';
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
            this.toast('Saving profile...', 'Snapshotting the active Meta account for 1-click switching.', 'info');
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
            this.toast('Switching Meta account...', 'Applying saved Facebook / Meta profile in 1 click.', 'info');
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
            Graph_API_Version__c: prof.apiVersion || 'v20.0',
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
            Account_Label__c: this.fieldRawValue('Account_Label__c'),
            Meta_App_Id__c: this.fieldRawValue('Meta_App_Id__c'),
            Display_Phone_Number__c: this.fieldRawValue('Display_Phone_Number__c'),
            WABA_Id__c: this.fieldRawValue('WABA_Id__c'),
            Phone_Number_Id__c: this.fieldRawValue('Phone_Number_Id__c'),
            Access_Token__c: '',
            App_Secret__c: '',
            Verify_Token__c: this.fieldRawValue('Verify_Token__c'),
            Graph_API_Version__c: this.fieldRawValue('Graph_API_Version__c') || 'v20.0',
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

    async handleDiscoverAssetsInModal() {
        this.modalVerifyBusy = true;
        this.discoveredWabas = [];
        try {
            const tok = this.accountForm.Access_Token__c || '';
            const ver = this.accountForm.Graph_API_Version__c || '';
            const res = await discoverMetaAssets({ accessToken: tok, apiVersion: ver });
            if (!res.ok) {
                this.modalVerifyResult = { ok: false, statusCode: res.statusCode, error: res.error || 'Could not list Meta Business / WABA accounts.' };
                return;
            }
            const wabas = (res.wabas || []).map((w) => ({
                ...w,
                phones: (w.phoneNumbers || []).map((p) => ({
                    ...p,
                    wabaId: w.id,
                    wabaName: w.name,
                    chipLabel: `${w.name || w.id} -> ${p.displayPhoneNumber || p.id}${p.verifiedName ? ' (' + p.verifiedName + ')' : ''}`
                }))
            }));
            this.discoveredWabas = wabas;
            const flatPhones = [];
            for (const w of wabas) flatPhones.push(...w.phones);
            this.wabaPhones = flatPhones.map((fp) => ({ ...fp, label: fp.chipLabel }));
            this.modalVerifyResult = {
                ok: true,
                statusCode: res.statusCode,
                apiVersion: res.apiVersion,
                verifiedName: `Found ${wabas.length} WABA(s)`,
                displayPhoneNumber: `${flatPhones.length} phone number(s) discovered`,
                qualityRating: flatPhones.length > 0 ? 'PICK ONE BELOW' : 'NO PHONES'
            };
        } catch (e) {
            this.modalVerifyResult = { ok: false, statusCode: 0, error: this.message(e) };
        } finally {
            this.modalVerifyBusy = false;
        }
    }

    // ---- Option B: Sign in with Facebook (OAuth) inside Salesforce ----

    stopOAuthPolling() {
        if (this.oauthPollTimer) {
            clearInterval(this.oauthPollTimer);
            this.oauthPollTimer = undefined;
        }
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
            if (!this.accountModalOpen) {
                this.openAccountModal();
            }
            this.accountForm = {
                ...this.accountForm,
                Meta_App_Id__c: res.appId || this.accountForm.Meta_App_Id__c,
                Access_Token__c: res.accessToken,
                Graph_API_Version__c: res.apiVersion || this.accountForm.Graph_API_Version__c
            };
            this.toast('Facebook connected!', 'OAuth token received. Loading your WABAs and WhatsApp phone numbers...', 'success');
            await this.handleDiscoverAssetsInModal();
        } catch (e) {
            this.stopOAuthPolling();
            this.toast('OAuth completion error', this.message(e), 'error');
        }
    }

    async handleFetchFromWaba() {
        this.modalVerifyBusy = true;
        this.wabaPhones = [];
        try {
            const res = await fetchWabaAccountDetails({
                wabaId: this.accountForm.WABA_Id__c,
                accessToken: this.accountForm.Access_Token__c,
                apiVersion: this.accountForm.Graph_API_Version__c
            });
            if (!res.ok) {
                this.modalVerifyResult = { ok: false, statusCode: res.statusCode, error: res.error || 'Could not load WABA details from Meta.' };
                return;
            }
            const list = (res.phoneNumbers || []).map((p) => ({
                ...p,
                wabaId: res.wabaId,
                wabaName: res.wabaName,
                label: `${p.displayPhoneNumber || p.id}${p.verifiedName ? ' · ' + p.verifiedName : ''}${p.qualityRating ? ' (' + p.qualityRating + ')' : ''}`
            }));
            this.wabaPhones = list;
            const updated = { ...this.accountForm };
            if (res.wabaName && !String(updated.Account_Label__c || '').trim()) {
                updated.Account_Label__c = res.wabaName;
            }
            if (list.length === 1) {
                updated.Phone_Number_Id__c = list[0].id;
                if (list[0].displayPhoneNumber) updated.Display_Phone_Number__c = list[0].displayPhoneNumber;
                if (list[0].verifiedName && !String(updated.Account_Label__c || '').trim()) {
                    updated.Account_Label__c = list[0].verifiedName;
                }
            }
            this.accountForm = updated;
            this.modalVerifyResult = {
                ok: true,
                statusCode: res.statusCode,
                apiVersion: res.apiVersion,
                verifiedName: res.wabaName || (list[0] && list[0].verifiedName) || 'WABA Loaded',
                displayPhoneNumber: list.length === 1 ? list[0].displayPhoneNumber : `${list.length} phone number(s) found — pick one below`,
                qualityRating: list.length === 1 ? list[0].qualityRating : 'READY'
            };
        } catch (e) {
            this.modalVerifyResult = { ok: false, statusCode: 0, error: this.message(e) };
        } finally {
            this.modalVerifyBusy = false;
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

    async verifyAccountModalWithMeta() {
        this.modalVerifyBusy = true;
        try {
            const res = await verifyDraftMetaConnection({
                phoneId: this.accountForm.Phone_Number_Id__c,
                accessToken: this.accountForm.Access_Token__c,
                apiVersion: this.accountForm.Graph_API_Version__c
            });
            this.modalVerifyResult = res;
            if (res.ok) {
                const updated = { ...this.accountForm };
                if (res.displayPhoneNumber) updated.Display_Phone_Number__c = res.displayPhoneNumber;
                if (res.verifiedName && !String(updated.Account_Label__c || '').trim()) {
                    updated.Account_Label__c = res.verifiedName;
                }
                this.accountForm = updated;
            }
        } catch (e) {
            this.modalVerifyResult = { ok: false, statusCode: 0, error: this.message(e) };
        } finally {
            this.modalVerifyBusy = false;
        }
    }

    async saveAccountModal() {
        if (this.saveAsProfileFlag) {
            const label = String(this.accountForm.Account_Label__c || '').trim();
            if (!label) {
                this.toast('Account Name required', 'Enter a Facebook / Meta Account Name so it can be saved as a 1-click profile.', 'warning');
                return;
            }
            this.saving = true;
            try {
                const groupId = await saveMetaProfile({
                    developerName: this.editingProfileDevName,
                    profileData: this.accountForm,
                    activateNow: true
                });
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
        this.connectionBusy = true;
        try {
            const res = await verifyDraftMetaConnection({
                phoneId: draftPhoneId,
                accessToken: draftToken,
                apiVersion: draftVer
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
        const waChanges = {};
        const waOriginal = {};
        for (const f of this.config?.fields || []) {
            if (f.record !== 'whatsapp' || f.section !== 'connection' || f.apiName === 'Display_Phone_Number__c') continue;
            if (f.kind === 'secret') {
                if (f.hasSecret) waChanges[f.apiName] = '';
            } else if (String(f.value || '').trim() !== '') {
                waChanges[f.apiName] = '';
                waOriginal[f.apiName] = f.value;
            }
        }
        if (Object.keys(waChanges).length === 0) {
            this.toast('Already at defaults', 'All Meta settings are already at default values.', 'info');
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
            this.toast('Resetting...', 'Restoring default Meta settings.', 'info');
            await this.load(false);
            this.startPolling(groupId);
        } catch (e) {
            this.toast('Could not reset', this.message(e), 'error', 'sticky');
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