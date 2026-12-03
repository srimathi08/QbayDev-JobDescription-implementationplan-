import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getCommunicationContext from '@salesforce/apex/CandidateCommunicationController.getCommunicationContext';
import getCommunicationHistory from '@salesforce/apex/CandidateCommunicationController.getCommunicationHistory';
import sendEmailCommunication from '@salesforce/apex/CandidateCommunicationController.sendEmailCommunication';
import sendWhatsAppCommunication from '@salesforce/apex/CandidateCommunicationController.sendWhatsAppCommunication';

export default class CandidateCommunicationCenter extends LightningElement {
    _recordId;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        if (value !== this._recordId) {
            this._recordId = value;
            this.resetStateForCandidateChange();
            if (value) {
                this.loadContext();
            }
        }
    }

    @track context;
    @track history = [];
    @track whatsappParams = [];

    isLoading = false;
    isSending = false;
    loadError = null;
    activeTab = 'EMAIL';
    historyFilter = 'ALL';

    // Email compose state
    emailRecipient = '';
    selectedEmailTemplateKey = '';
    selectedEmailTemplateLabel = 'Custom Message';
    emailSubject = '';
    emailBody = '';
    selectedAttachmentIds = [];
    showEmailPreview = false;

    // WhatsApp compose state
    selectedWhatsAppTemplateName = '';

    // Modals & idempotency
    confirmModalOpen = false;
    pendingChannel = null;
    pendingSubmissionKey = null;
    inspectedEntry = null;

    resetStateForCandidateChange() {
        this.context = null;
        this.history = [];
        this.loadError = null;
        this.emailRecipient = '';
        this.selectedEmailTemplateKey = '';
        this.selectedEmailTemplateLabel = 'Custom Message';
        this.emailSubject = '';
        this.emailBody = '';
        this.selectedAttachmentIds = [];
        this.showEmailPreview = false;
        this.selectedWhatsAppTemplateName = '';
        this.whatsappParams = [];
        this.confirmModalOpen = false;
        this.pendingChannel = null;
        this.pendingSubmissionKey = null;
        this.inspectedEntry = null;
    }

    async loadContext() {
        this.isLoading = true;
        this.loadError = null;
        try {
            const data = await getCommunicationContext({ accountId: this._recordId });
            this.context = data;
            this.emailRecipient = data.candidateEmail || '';
            this.history = this.decorateHistory(data.history || []);

            if (data.emailTemplates && data.emailTemplates.length > 0 && !this.selectedEmailTemplateKey) {
                this.applyEmailTemplate(data.emailTemplates[0].key);
            }
            if (data.whatsappTemplates && data.whatsappTemplates.length > 0 && !this.selectedWhatsAppTemplateName) {
                this.applyWhatsAppTemplate(data.whatsappTemplates[0].name);
            }
        } catch (err) {
            this.loadError = this.extractError(err);
        } finally {
            this.isLoading = false;
        }
    }

    async handleRefresh() {
        if (!this._recordId) return;
        await this.loadContext();
    }

    // =========================================================================
    // Computed Display Getters
    // =========================================================================

    get hasContext() {
        return Boolean(this.context && !this.loadError);
    }

    get isEmailTab() {
        return this.activeTab === 'EMAIL';
    }

    get isWhatsAppTab() {
        return this.activeTab === 'WHATSAPP';
    }

    get emailTabClass() {
        return `ccc-tab ${this.isEmailTab ? 'is-active' : ''}`;
    }

    get whatsappTabClass() {
        return `ccc-tab ${this.isWhatsAppTab ? 'is-active' : ''}`;
    }

    get emailQuickBtnClass() {
        return `ccc-quick-btn ${this.isEmailTab ? 'is-active' : ''}`;
    }

    get whatsappQuickBtnClass() {
        return `ccc-quick-btn ${this.isWhatsAppTab ? 'is-active' : ''}`;
    }

    get displayEmail() {
        return this.context?.candidateEmail || 'Not available';
    }

    get displayWhatsApp() {
        if (!this.context) return 'Not available';
        if (this.context.whatsappNumber) {
            return this.context.countryCode
                ? `${this.context.whatsappNumber} (${this.context.countryCode})`
                : this.context.whatsappNumber;
        }
        return 'Not available';
    }

    get displayLastComm() {
        return this.context?.lastCommunicationFormatted || 'No prior messages';
    }

    get hasValidEmail() {
        return Boolean(this.context?.candidateEmail && this.isValidEmailFormat(this.emailRecipient || this.context.candidateEmail));
    }

    get isRecipientLocked() {
        return !this.context?.canEditRecipient;
    }

    get emailPillClass() {
        return `ccc-pill ${this.context?.emailAvailable ? 'ccc-pill-ok' : 'ccc-pill-warn'}`;
    }

    get emailPillText() {
        if (this.context?.emailOptedOut) return 'Email: Opted Out';
        return this.context?.emailAvailable ? 'Email: Available' : 'Email: Unavailable';
    }

    get whatsappPillClass() {
        return `ccc-pill ${this.context?.whatsappAvailable ? 'ccc-pill-ok' : 'ccc-pill-warn'}`;
    }

    get whatsappPillText() {
        if (!this.context?.whatsappNumberValid) return 'WhatsApp: Number Invalid/Missing';
        if (!this.context?.whatsappOptedIn) return 'WhatsApp: Opt-In Required';
        return 'WhatsApp: Opted In & Ready';
    }

    get whatsappNumberErrorText() {
        return this.context?.whatsappNumberError || 'Candidate mobile number is invalid or missing country code.';
    }

    get emailTemplateOptions() {
        return (this.context?.emailTemplates || []).map((t) => ({
            label: t.label,
            value: t.key
        }));
    }

    get whatsappTemplateOptions() {
        return (this.context?.whatsappTemplates || []).map((t) => ({
            label: `${t.label} (${t.language})`,
            value: t.name
        }));
    }

    get selectedWhatsAppTemplate() {
        return (this.context?.whatsappTemplates || []).find(
            (t) => t.name === this.selectedWhatsAppTemplateName
        );
    }

    get waTemplateBadgeClass() {
        return this.selectedWhatsAppTemplate?.approvedInMeta
            ? 'ccc-pill ccc-pill-light-ok'
            : 'ccc-pill ccc-pill-light-warn';
    }

    get hasWhatsAppParams() {
        return this.whatsappParams.length > 0;
    }

    get whatsappPreviewText() {
        const tpl = this.selectedWhatsAppTemplate;
        if (!tpl) return 'Select an approved WhatsApp template to preview.';
        let text = tpl.bodyText || '';
        this.whatsappParams.forEach((p, idx) => {
            const token = `{{${idx + 1}}}`;
            text = text.split(token).join(p.value ? p.value : token);
        });
        return text;
    }

    get renderedEmailSubject() {
        return this.resolveMergeTokens(this.emailSubject);
    }

    get renderedEmailBody() {
        return this.resolveMergeTokens(this.emailBody);
    }

    get missingEmailTokens() {
        const tokens = new Set();
        const regex = /\{!([A-Za-z0-9_]+)\}/g;
        for (const text of [this.renderedEmailSubject, this.renderedEmailBody]) {
            if (!text) continue;
            let match;
            while ((match = regex.exec(text)) !== null) {
                tokens.add(match[1]);
            }
        }
        return Array.from(tokens);
    }

    get missingEmailTokensText() {
        return this.missingEmailTokens.join(', ');
    }

    get hasAvailableFiles() {
        return Boolean(this.context?.availableFiles && this.context.availableFiles.length > 0);
    }

    get fileOptions() {
        return (this.context?.availableFiles || []).map((f) => ({
            label: `${f.title}${f.extension ? '.' + f.extension : ''} (${f.createdLabel})`,
            value: f.documentId
        }));
    }

    get emailPreviewButtonLabel() {
        return this.showEmailPreview ? 'Hide Preview' : 'Preview Email';
    }

    get isSendEmailDisabled() {
        return (
            this.isSending ||
            !this.context?.canSend ||
            this.context?.emailOptedOut ||
            !this.isValidEmailFormat(this.emailRecipient) ||
            !this.emailSubject?.trim() ||
            !this.emailBody?.trim() ||
            this.missingEmailTokens.length > 0
        );
    }

    get isSendWhatsAppDisabled() {
        const missingParam = this.whatsappParams.some((p) => !p.value || !p.value.trim());
        return (
            this.isSending ||
            !this.context?.canSend ||
            !this.context?.whatsappOptedIn ||
            !this.context?.whatsappNumberValid ||
            !this.selectedWhatsAppTemplateName ||
            missingParam
        );
    }

    get historyFilterOptions() {
        return [
            { label: 'All Channels', value: 'ALL' },
            { label: 'Email Only', value: 'Email' },
            { label: 'WhatsApp Only', value: 'WhatsApp' }
        ];
    }

    get filteredHistory() {
        if (this.historyFilter === 'ALL') return this.history;
        return this.history.filter((h) => h.channel === this.historyFilter);
    }

    get filteredHistoryCount() {
        return this.filteredHistory.length;
    }

    get hasFilteredHistory() {
        return this.filteredHistory.length > 0;
    }

    get confirmTitle() {
        return this.pendingChannel === 'EMAIL' ? 'Confirm Email Send' : 'Confirm WhatsApp Send';
    }

    get confirmPrompt() {
        if (this.pendingChannel === 'EMAIL') {
            return `Send this email to ${this.emailRecipient}?`;
        }
        return `Send approved WhatsApp template "${this.selectedWhatsAppTemplate?.label || this.selectedWhatsAppTemplateName}" to ${this.displayWhatsApp}?`;
    }

    get confirmPreview() {
        if (this.pendingChannel === 'EMAIL') {
            return `Subject: ${this.renderedEmailSubject}\n\n${this.renderedEmailBody}`;
        }
        return this.whatsappPreviewText;
    }

    // =========================================================================
    // Event Handlers
    // =========================================================================

    selectEmailTab() {
        this.activeTab = 'EMAIL';
    }

    selectWhatsAppTab() {
        this.activeTab = 'WHATSAPP';
    }

    handleEmailRecipientChange(event) {
        this.emailRecipient = event.detail.value;
    }

    handleEmailTemplateChange(event) {
        this.applyEmailTemplate(event.detail.value);
    }

    applyEmailTemplate(key) {
        this.selectedEmailTemplateKey = key;
        const tpl = (this.context?.emailTemplates || []).find((t) => t.key === key);
        if (!tpl) return;
        this.selectedEmailTemplateLabel = tpl.label;
        this.emailSubject = this.resolveMergeTokens(tpl.subject);
        this.emailBody = this.resolveMergeTokens(tpl.body);
    }

    handleEmailSubjectChange(event) {
        this.emailSubject = event.detail.value;
    }

    handleEmailBodyChange(event) {
        this.emailBody = event.detail.value;
    }

    handleAttachmentSelection(event) {
        const selected = event.detail.value || [];
        if (selected.length > 5) {
            this.showToast('Limit Reached', 'You can select up to 5 attachments per email.', 'warning');
            this.selectedAttachmentIds = selected.slice(0, 5);
            return;
        }
        this.selectedAttachmentIds = selected;
    }

    async handleFileUploadFinished(event) {
        const uploaded = event.detail.files || [];
        const newIds = uploaded.map((f) => f.documentId).filter(Boolean);
        await this.loadContext();
        const combined = Array.from(new Set([...this.selectedAttachmentIds, ...newIds])).slice(0, 5);
        this.selectedAttachmentIds = combined;
        this.showToast('File Uploaded', 'Attachment added to candidate files.', 'success');
    }

    toggleEmailPreview() {
        this.showEmailPreview = !this.showEmailPreview;
    }

    handleWhatsAppTemplateChange(event) {
        this.applyWhatsAppTemplate(event.detail.value);
    }

    applyWhatsAppTemplate(name) {
        this.selectedWhatsAppTemplateName = name;
        const tpl = this.selectedWhatsAppTemplate;
        const count = tpl?.parameterCount || 0;
        const mv = this.context?.mergeValues || {};
        const defaults = [
            mv.First_Name || mv.Candidate_Name || '',
            mv.Job_Role || mv.Recruiter_Name || '',
            mv.Interview_Date || mv.Company_Name || '',
            mv.Interview_Time || ''
        ];
        const nextParams = [];
        for (let i = 0; i < count; i++) {
            nextParams.push({
                index: i,
                label: `Variable {{${i + 1}}}`,
                value: defaults[i] || ''
            });
        }
        this.whatsappParams = nextParams;
    }

    handleWhatsAppParamChange(event) {
        const idx = Number(event.target.dataset.index);
        const val = event.detail.value;
        this.whatsappParams = this.whatsappParams.map((p) =>
            p.index === idx ? { ...p, value: val } : p
        );
    }

    handleHistoryFilterChange(event) {
        this.historyFilter = event.detail.value;
    }

    handleInspectHistory(event) {
        const id = event.currentTarget.dataset.id;
        this.inspectedEntry = this.history.find((h) => h.id === id) || null;
    }

    closeInspectModal() {
        this.inspectedEntry = null;
    }

    openEmailConfirmation() {
        if (this.isSendEmailDisabled) return;
        this.pendingChannel = 'EMAIL';
        this.pendingSubmissionKey = this.generateSubmissionKey('EM');
        this.confirmModalOpen = true;
    }

    openWhatsAppConfirmation() {
        if (this.isSendWhatsAppDisabled) return;
        this.pendingChannel = 'WHATSAPP';
        this.pendingSubmissionKey = this.generateSubmissionKey('WA');
        this.confirmModalOpen = true;
    }

    closeConfirmation() {
        if (this.isSending) return;
        this.confirmModalOpen = false;
        this.pendingChannel = null;
        this.pendingSubmissionKey = null;
    }

    async executeConfirmedSend() {
        if (this.isSending || !this.pendingChannel || !this.pendingSubmissionKey) return;
        this.isSending = true;
        try {
            let outcome;
            if (this.pendingChannel === 'EMAIL') {
                const payload = {
                    accountId: this._recordId,
                    recipientEmail: this.emailRecipient.trim(),
                    subject: this.renderedEmailSubject,
                    body: this.renderedEmailBody,
                    templateName: this.selectedEmailTemplateLabel,
                    attachmentIds: this.selectedAttachmentIds,
                    clientSubmissionKey: this.pendingSubmissionKey
                };
                outcome = await sendEmailCommunication({ payloadJson: JSON.stringify(payload) });
            } else {
                const tpl = this.selectedWhatsAppTemplate;
                const payload = {
                    accountId: this._recordId,
                    templateName: tpl?.name || this.selectedWhatsAppTemplateName,
                    templateLabel: tpl?.label || this.selectedWhatsAppTemplateName,
                    languageCode: tpl?.language || 'en_US',
                    previewBody: this.whatsappPreviewText,
                    bodyParameters: this.whatsappParams.map((p) => p.value),
                    clientSubmissionKey: this.pendingSubmissionKey
                };
                outcome = await sendWhatsAppCommunication({ payloadJson: JSON.stringify(payload) });
            }

            if (outcome?.success) {
                this.showToast('Message Sent', outcome.message, 'success');
            } else {
                this.showToast('Delivery Failed', outcome?.message || 'Send failed.', 'error');
            }

            const refreshed = await getCommunicationHistory({ accountId: this._recordId });
            this.history = this.decorateHistory(refreshed || []);
            if (this.history.length > 0 && this.context) {
                this.context = {
                    ...this.context,
                    lastCommunicationFormatted: this.history[0].sentDateFormatted
                };
            }
            this.confirmModalOpen = false;
            this.pendingChannel = null;
            this.pendingSubmissionKey = null;
        } catch (err) {
            this.showToast('Send Error', this.extractError(err), 'error');
        } finally {
            this.isSending = false;
        }
    }

    // =========================================================================
    // Helpers
    // =========================================================================

    resolveMergeTokens(raw) {
        if (!raw) return '';
        let out = raw;
        const values = this.context?.mergeValues || {};
        Object.keys(values).forEach((key) => {
            const val = values[key];
            if (val) {
                out = out.split(`{!${key}}`).join(val);
            }
        });
        return out;
    }

    decorateHistory(items) {
        return items.map((item) => {
            let statusClass = 'ccc-pill ccc-pill-light-info';
            if (item.status === 'Sent' || item.status === 'Delivered' || item.status === 'Read') {
                statusClass = 'ccc-pill ccc-pill-light-ok';
            } else if (item.status === 'Queued' || item.status === 'Draft') {
                statusClass = 'ccc-pill ccc-pill-light-warn';
            } else if (item.status === 'Failed') {
                statusClass = 'ccc-pill ccc-pill-light-danger';
            }
            return {
                ...item,
                displayTitle: item.subject || item.templateName || `${item.channel} Message`,
                channelBadgeClass: 'ccc-pill ccc-pill-light-info',
                statusBadgeClass: statusClass
            };
        });
    }

    isValidEmailFormat(email) {
        if (!email) return false;
        return /^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$/.test(email.trim());
    }

    generateSubmissionKey(prefix) {
        return `${prefix}-${this._recordId}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
    }

    extractError(error) {
        if (!error) return 'An unexpected error occurred.';
        if (Array.isArray(error.body)) {
            return error.body.map((e) => e.message).join(', ');
        }
        if (error.body && error.body.message) {
            return error.body.message;
        }
        return error.message || 'Unknown error';
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}