import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getConnectContext from '@salesforce/apex/ConnectConversationService.getConnectContext';
import sendCandidateConnectEmail from '@salesforce/apex/ConnectConversationService.sendCandidateConnectEmail';
import closeConversation from '@salesforce/apex/ConnectConversationService.closeConversation';

export default class CandidateConversationTimeline extends LightningElement {
    _recordId;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        if (value !== this._recordId) {
            this._recordId = value;
            this.selectedRef = 'ALL';
            this.context = null;
            this.loadError = null;
            if (value) {
                this.loadTimeline();
            }
        }
    }

    @track context;
    isLoading = false;
    isSending = false;
    loadError = null;
    selectedRef = 'ALL';

    continueOpen = false;
    replySubject = '';
    replyHtmlBody = '';

    async loadTimeline() {
        this.isLoading = true;
        this.loadError = null;
        try {
            this.context = await getConnectContext({ accountId: this._recordId });
        } catch (err) {
            this.loadError = this.extractError(err);
        } finally {
            this.isLoading = false;
        }
    }

    @api
    async refresh() {
        if (this._recordId) {
            await this.loadTimeline();
        }
    }

    async handleRefresh() {
        await this.refresh();
    }

    get isReady() {
        return Boolean(this.context && this.context.connectEnabled && !this.loadError);
    }

    get conversationFilterOptions() {
        const opts = [{ label: 'All Conversations', value: 'ALL' }];
        (this.context?.conversations || []).forEach((c) => {
            opts.push({
                label: `${c.conversationRef} — ${c.status} (${c.messageCount})`,
                value: c.conversationRef
            });
        });
        return opts;
    }

    get selectedSummary() {
        if (this.selectedRef === 'ALL') return null;
        return (this.context?.conversations || []).find((c) => c.conversationRef === this.selectedRef) || null;
    }

    get canContinueSelected() {
        return Boolean(
            this.selectedSummary &&
            !this.selectedSummary.isClosed &&
            this.context?.canSend &&
            !this.context?.doNotContact &&
            !this.context?.emailOptedOut
        );
    }

    get canCloseSelected() {
        return Boolean(this.selectedSummary && !this.selectedSummary.isClosed && this.context?.canClose);
    }

    get filteredMessages() {
        const msgs = this.context?.messages || [];
        const subset = this.selectedRef === 'ALL' ? msgs : msgs.filter((m) => m.conversationRef === this.selectedRef);
        return subset.map((m) => ({
            ...m,
            directionLabel: m.isInbound ? 'Candidate Reply (Inbound)' : 'Recruiter Email (Outbound)',
            cardClass: `cct-msg ${m.isInbound ? 'cct-msg-inbound' : 'cct-msg-outbound'}`,
            directionBadgeClass: `cct-badge ${m.isInbound ? 'cct-badge-in' : 'cct-badge-out'}`,
            displayStatus: m.conversationStatus || m.deliveryStatus || 'Sent',
            statusBadgeClass:
                m.conversationStatus === 'Closed' || m.deliveryStatus === 'Failed'
                    ? 'cct-badge cct-badge-closed'
                    : 'cct-badge cct-badge-status'
        }));
    }

    get filteredMessagesCount() {
        return this.filteredMessages.length;
    }

    get hasMessages() {
        return this.filteredMessages.length > 0;
    }

    handleFilterChange(event) {
        this.selectedRef = event.detail.value;
    }

    openContinueModal() {
        if (!this.selectedSummary) return;
        this.replySubject = this.selectedSummary.subject || `Follow-up ${this.selectedRef}`;
        this.replyHtmlBody = '<p>Hello,</p><p><br/></p><p>Regards,<br/>QuadroBay Recruiting Team</p>';
        this.continueOpen = true;
    }

    closeContinueModal() {
        if (!this.isSending) {
            this.continueOpen = false;
        }
    }

    handleReplySubjectChange(event) {
        this.replySubject = event.detail.value;
    }

    handleReplyBodyChange(event) {
        this.replyHtmlBody = event.detail.value;
    }

    async handleSendFollowUp() {
        if (this.isSending || !this.selectedSummary) return;
        const plain = (this.replyHtmlBody || '').replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim();
        if (!this.replySubject?.trim() || !plain) {
            this.showToast('Missing Fields', 'Subject and message are required.', 'warning');
            return;
        }
        this.isSending = true;
        try {
            const payload = {
                accountId: this._recordId,
                conversationRef: this.selectedRef,
                recipientEmail: this.context.candidateEmail,
                subject: this.replySubject.trim(),
                htmlBody: this.replyHtmlBody,
                plainBody: plain,
                templateName: 'Conversation Follow-Up',
                attachmentIds: [],
                includeReplyLink: true,
                clientSubmissionKey: `CONTFU-${this._recordId}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`
            };
            const res = await sendCandidateConnectEmail({ payloadJson: JSON.stringify(payload) });
            if (res?.success) {
                this.showToast('Follow-Up Sent', res.message, 'success');
                this.continueOpen = false;
                await this.loadTimeline();
            } else {
                this.showToast('Send Failed', res?.message || 'Unable to send follow-up.', 'error');
            }
        } catch (err) {
            this.showToast('Send Error', this.extractError(err), 'error');
        } finally {
            this.isSending = false;
        }
    }

    async handleCloseConversation() {
        if (!this.selectedSummary) return;
        this.isLoading = true;
        try {
            const msg = await closeConversation({
                accountId: this._recordId,
                conversationRef: this.selectedRef
            });
            this.showToast('Conversation Closed', msg, 'success');
            await this.loadTimeline();
        } catch (err) {
            this.showToast('Error', this.extractError(err), 'error');
        } finally {
            this.isLoading = false;
        }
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