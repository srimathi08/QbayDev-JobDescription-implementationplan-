import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getConnectContext from '@salesforce/apex/ConnectConversationService.getConnectContext';
import sendCandidateConnectEmail from '@salesforce/apex/ConnectConversationService.sendCandidateConnectEmail';

export default class CandidateSendMessage extends LightningElement {
    _recordId;
    _selectedConversationRef = '';

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        if (value !== this._recordId) {
            this._recordId = value;
            this.resetComposer();
            if (value) {
                this.loadContext();
            }
        }
    }

    @api
    get selectedConversationRef() {
        return this._selectedConversationRef;
    }
    set selectedConversationRef(value) {
        this._selectedConversationRef = value || '';
    }

    @track context;
    isLoading = false;
    isSending = false;
    loadError = null;
    confirmOpen = false;

    recipientEmail = '';
    selectedTemplateKey = '';
    selectedTemplateLabel = 'Custom Message';
    subject = '';
    htmlBody = '';
    includeReplyLink = true;
    selectedAttachmentIds = [];
    submissionKey = null;

    resetComposer() {
        this.context = null;
        this.loadError = null;
        this.confirmOpen = false;
        this.recipientEmail = '';
        this.selectedTemplateKey = '';
        this.selectedTemplateLabel = 'Custom Message';
        this.subject = '';
        this.htmlBody = '';
        this._selectedConversationRef = '';
        this.selectedAttachmentIds = [];
    }

    async loadContext() {
        this.isLoading = true;
        this.loadError = null;
        try {
            const data = await getConnectContext({ accountId: this._recordId });
            this.context = data;
            this.recipientEmail = data.candidateEmail || '';
            if (data.connectEnabled && data.templates && data.templates.length > 0 && !this.selectedTemplateKey) {
                const preferred = data.templates.find((t) => t.key === 'job_opportunity') || data.templates[0];
                this.applyTemplate(preferred.key);
            }
        } catch (err) {
            this.loadError = this.extractError(err);
        } finally {
            this.isLoading = false;
        }
    }

    async handleRefresh() {
        if (this._recordId) {
            await this.loadContext();
        }
    }

    get showDisabledBanner() {
        return Boolean(this.context && !this.context.connectEnabled && !this.loadError);
    }

    get isReady() {
        return Boolean(this.context && this.context.connectEnabled && !this.loadError);
    }

    get isRecipientLocked() {
        return !this.context?.canEditRecipient;
    }

    get conversationOptions() {
        const opts = [{ label: 'Start New Conversation (auto QB-xxxx)', value: '' }];
        (this.context?.conversations || [])
            .filter((c) => !c.isClosed)
            .forEach((c) => {
                opts.push({
                    label: `${c.conversationRef} — ${c.subject || 'Thread'} (${c.status})`,
                    value: c.conversationRef
                });
            });
        return opts;
    }

    get templateOptions() {
        return (this.context?.templates || []).map((t) => ({
            label: t.label,
            value: t.key
        }));
    }

    get hasFiles() {
        return Boolean(this.context?.availableFiles && this.context.availableFiles.length > 0);
    }

    get fileOptions() {
        return (this.context?.availableFiles || []).map((f) => ({
            label: `${f.title}${f.extension ? '.' + f.extension : ''} (${f.createdLabel})`,
            value: f.documentId
        }));
    }

    get threadActionLabel() {
        return this._selectedConversationRef
            ? `Continuing ${this._selectedConversationRef}`
            : 'New conversation reference on send';
    }

    get resolvedSubject() {
        return this.resolveMergeTokens(this.subject);
    }

    get plainTextPreview() {
        const resolved = this.resolveMergeTokens(this.htmlBody);
        return resolved.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim();
    }

    get unresolvedTokens() {
        const found = new Set();
        const regex = /\{!([A-Za-z0-9_]+)\}/g;
        for (const str of [this.resolvedSubject, this.plainTextPreview]) {
            if (!str) continue;
            let m;
            while ((m = regex.exec(str)) !== null) {
                found.add(m[1]);
            }
        }
        return Array.from(found);
    }

    get unresolvedTokensText() {
        return this.unresolvedTokens.join(', ');
    }

    get isSendDisabled() {
        return (
            this.isSending ||
            !this.context?.connectEnabled ||
            !this.context?.canSend ||
            this.context?.doNotContact ||
            this.context?.emailOptedOut ||
            !this.isValidEmail(this.recipientEmail) ||
            !this.subject?.trim() ||
            !this.plainTextPreview ||
            this.unresolvedTokens.length > 0
        );
    }

    handleConversationChange(event) {
        this._selectedConversationRef = event.detail.value;
    }

    handleRecipientChange(event) {
        this.recipientEmail = event.detail.value;
    }

    handleTemplateChange(event) {
        this.applyTemplate(event.detail.value);
    }

    applyTemplate(key) {
        this.selectedTemplateKey = key;
        const tpl = (this.context?.templates || []).find((t) => t.key === key);
        if (!tpl) return;
        this.selectedTemplateLabel = tpl.label;
        this.subject = this.resolveMergeTokens(tpl.subject);
        const bodyHtml = this.resolveMergeTokens(tpl.body).replace(/\n/g, '<br/>');
        this.htmlBody = `<p>${bodyHtml}</p>`;
    }

    handleSubjectChange(event) {
        this.subject = event.detail.value;
    }

    handleBodyChange(event) {
        this.htmlBody = event.detail.value;
    }

    handleReplyLinkToggle(event) {
        this.includeReplyLink = event.detail.checked;
    }

    handleAttachmentSelection(event) {
        const vals = event.detail.value || [];
        if (vals.length > 5) {
            this.showToast('Limit Reached', 'Maximum 5 attachments allowed.', 'warning');
            this.selectedAttachmentIds = vals.slice(0, 5);
            return;
        }
        this.selectedAttachmentIds = vals;
    }

    async handleFileUploadFinished(event) {
        const uploaded = (event.detail.files || []).map((f) => f.documentId).filter(Boolean);
        await this.loadContext();
        this.selectedAttachmentIds = Array.from(new Set([...this.selectedAttachmentIds, ...uploaded])).slice(0, 5);
        this.showToast('Uploaded', 'Attachment added to candidate record.', 'success');
    }

    openConfirmModal() {
        if (this.isSendDisabled) return;
        this.submissionKey = `CONN-${this._recordId}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
        this.confirmOpen = true;
    }

    closeConfirmModal() {
        if (!this.isSending) {
            this.confirmOpen = false;
            this.submissionKey = null;
        }
    }

    async handleConfirmedSend() {
        if (this.isSending || !this.submissionKey) return;
        this.isSending = true;
        try {
            const payload = {
                accountId: this._recordId,
                conversationRef: this._selectedConversationRef || null,
                recipientEmail: this.recipientEmail.trim(),
                subject: this.resolvedSubject,
                htmlBody: this.resolveMergeTokens(this.htmlBody),
                plainBody: this.plainTextPreview,
                templateName: this.selectedTemplateLabel,
                attachmentIds: this.selectedAttachmentIds,
                includeReplyLink: this.includeReplyLink,
                clientSubmissionKey: this.submissionKey
            };
            const res = await sendCandidateConnectEmail({ payloadJson: JSON.stringify(payload) });
            if (res?.success) {
                this.showToast('Email Sent', res.message, 'success');
                this._selectedConversationRef = res.conversationRef;
                await this.loadContext();
                this.dispatchEvent(new CustomEvent('messagesent', { detail: { conversationRef: res.conversationRef } }));
            } else {
                this.showToast('Send Failed', res?.message || 'Unable to send email.', 'error');
            }
            this.confirmOpen = false;
            this.submissionKey = null;
        } catch (err) {
            this.showToast('Send Error', this.extractError(err), 'error');
        } finally {
            this.isSending = false;
        }
    }

    resolveMergeTokens(raw) {
        if (!raw) return '';
        let out = raw;
        const vals = this.context?.mergeValues || {};
        Object.keys(vals).forEach((k) => {
            if (vals[k]) {
                out = out.split(`{!${k}}`).join(vals[k]);
            }
        });
        return out;
    }

    isValidEmail(email) {
        return Boolean(email && /^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$/.test(email.trim()));
    }

    extractError(error) {
        if (!error) return 'Unknown error';
        if (Array.isArray(error.body)) return error.body.map((e) => e.message).join(', ');
        if (error.body && error.body.message) return error.body.message;
        return error.message || 'Unknown error';
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}