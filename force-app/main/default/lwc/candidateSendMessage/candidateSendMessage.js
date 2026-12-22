import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import LightningConfirm from 'lightning/confirm';
import getConnectContext from '@salesforce/apex/ConnectConversationService.getConnectContext';
import sendCandidateConnectEmail from '@salesforce/apex/ConnectConversationService.sendCandidateConnectEmail';
import closeConversation from '@salesforce/apex/ConnectConversationService.closeConversation';

/**
 * Candidate "Emails" tab (redesigned 17-12-2026): a standard-looking email composer plus the email history
 * (sent emails and candidate replies) in one component. Server side is unchanged: ConnectConversationService.
 */
const TOKEN_RE = /\{!([A-Za-z0-9_]+)\}/g;
const CHANGED_EVENT = 'qb_candidate_conversations_changed';
const TOKEN_LABELS = {
    Job_Role: 'Job role',
    Company_Name: 'Company',
    Interview_Date: 'Interview date',
    Interview_Time: 'Interview time',
    Interview_Location: 'Interview location / mode',
    First_Name: 'First name',
    Candidate_Name: 'Candidate name',
    Recruiter_Name: 'Your name',
    Recruiter_Email: 'Your email'
};

const MAX_EMAIL_BYTES = 10 * 1024 * 1024; // same as CandidateEmailService.MAX_TOTAL_ATTACHMENT_BYTES
function formatMb(bytes) {
    const b = bytes || 0;
    return b >= 1024 * 1024 ? (b / 1024 / 1024).toFixed(1) + ' MB' : Math.max(1, Math.round(b / 1024)) + ' KB';
}
function fileLabel(f) {
    return `${f.title}${f.extension && !String(f.title || '').toLowerCase().endsWith('.' + f.extension.toLowerCase()) ? '.' + f.extension : ''}`;
}

export default class CandidateSendMessage extends LightningElement {
    _recordId;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        if (value !== this._recordId) {
            this._recordId = value;
            this.resetComposer();
            this.context = null;
            if (value) {
                this.loadContext();
            }
        }
    }

    // public property kept for compatibility with the earlier version; not used by the page
    _convRef = '';

    @api
    get selectedConversationRef() {
        return this._convRef;
    }
    set selectedConversationRef(value) {
        this._convRef = value || '';
    }

    /** When true (used by the Candidate contact popup) the compose form opens as soon as the data is loaded. */
    @api startComposing = false;

    /** 18-12-2026: with startComposing, open the form as a reply in this conversation (Recruiter inbox › Reply). */
    @api replyToRef;

    connectedCallback() {
        this._onChanged = (e) => {
            if (e.detail && e.detail.recordId === this._recordId && e.detail.source !== this) this.loadContext();
        };
        window.addEventListener(CHANGED_EVENT, this._onChanged);
    }

    disconnectedCallback() {
        window.removeEventListener(CHANGED_EVENT, this._onChanged);
    }

    notifyChanged() {
        window.dispatchEvent(new CustomEvent(CHANGED_EVENT, { detail: { recordId: this._recordId, source: this } }));
    }

    // template text before the "fill in" values are applied, so typing updates the email live
    rawSubject = null;
    rawBody = null;
    subjectEdited = false;
    bodyEdited = false;
    templateTokens = [];

    @track context;
    @track extraValues = {};
    @track expanded = {};
    isLoading = false;
    isSending = false;
    loadError = null;
    composerOpen = false;
    historyFilter = 'ALL';

    recipientEmail = '';
    selectedTemplateKey = '';
    selectedTemplateLabel = 'Custom Message';
    subject = '';
    htmlBody = '';
    selectedAttachmentIds = [];

    // ---------- loading ----------
    async loadContext() {
        this.isLoading = true;
        this.loadError = null;
        try {
            this.context = await getConnectContext({ accountId: this._recordId });
            if (!this.composerOpen) {
                this.recipientEmail = this.context.candidateEmail || '';
                if (this.startComposing && !this._autoOpened && !this.cannotSend) {
                    this._autoOpened = true;
                    const conv = this.replyToRef
                        ? (this.context.conversations || []).find((c) => c.conversationRef === this.replyToRef && !c.isClosed)
                        : null;
                    if (conv) {
                        this.openReply(this.replyToRef);
                    } else {
                        this.openNewEmail();
                    }
                }
            }
        } catch (err) {
            this.loadError = this.extractError(err);
        } finally {
            this.isLoading = false;
        }
    }

    handleRefresh() {
        if (this._recordId) this.loadContext();
    }

    resetComposer() {
        this.composerOpen = false;
        this.selectedConversationRef = '';
        this.recipientEmail = this.context?.candidateEmail || '';
        this.selectedTemplateKey = '';
        this.selectedTemplateLabel = 'Custom Message';
        this.subject = '';
        this.htmlBody = '';
        this.selectedAttachmentIds = [];
        this.extraValues = {};
        this.rawSubject = null;
        this.rawBody = null;
        this.subjectEdited = false;
        this.bodyEdited = false;
        this.templateTokens = [];
    }

    // ---------- state ----------
    get showDisabledBanner() {
        return Boolean(this.context && !this.context.connectEnabled && !this.loadError);
    }

    get isReady() {
        return Boolean(this.context && this.context.connectEnabled && !this.loadError);
    }

    get blockReasons() {
        const out = [];
        if (!this.context) return out;
        if (!this.context.canSend) out.push('You do not have permission to email candidates. Ask your administrator.');
        if (this.context.doNotContact) out.push('Do Not Contact is set on this candidate, so emails cannot be sent.');
        if (this.context.emailOptedOut) out.push('This candidate has opted out of emails.');
        if (!this.context.candidateEmail) out.push('This candidate has no email address.');
        return out;
    }

    get cannotSend() {
        return !this.context?.canSend || this.context?.doNotContact || this.context?.emailOptedOut;
    }

    get isRecipientLocked() {
        return !this.context?.canEditRecipient;
    }

    get openConversations() {
        return (this.context?.conversations || []).filter((c) => !c.isClosed);
    }

    get conversationOptions() {
        const opts = [{ label: 'New email', value: '' }];
        this.openConversations.forEach((c) => {
            opts.push({ label: `Reply in: ${this.cleanSubject(c.subject) || 'Earlier email'} (${c.status})`, value: c.conversationRef });
        });
        return opts;
    }

    get templateOptions() {
        return [{ label: 'None', value: '' }].concat(
            (this.context?.templates || []).map((t) => ({ label: t.label, value: t.key }))
        );
    }

    get hasFiles() {
        return (this.context?.availableFiles || []).length > 0;
    }

    // 22-12-2026 (QA CM-EML-005): an email can carry 10 MB of files in all; bigger files are not offered
    get fileOptions() {
        return (this.context?.availableFiles || [])
            .filter((f) => !(f.sizeBytes > MAX_EMAIL_BYTES))
            .map((f) => ({
                label: `${fileLabel(f)} (${formatMb(f.sizeBytes)})`,
                value: f.documentId
            }));
    }
    get tooBigFiles() {
        return (this.context?.availableFiles || []).filter((f) => f.sizeBytes > MAX_EMAIL_BYTES);
    }
    get tooBigText() {
        const big = this.tooBigFiles;
        return big.length
            ? 'Too big to attach (over 10 MB): ' + big.map((f) => `${fileLabel(f)} (${formatMb(f.sizeBytes)})`).join(', ')
            : '';
    }
    selectedBytes(ids) {
        const byId = new Map((this.context?.availableFiles || []).map((f) => [f.documentId, f.sizeBytes || 0]));
        return (ids || []).reduce((t, id) => t + (byId.get(id) || 0), 0);
    }
    get attachmentsTooBig() {
        return this.selectedBytes(this.selectedAttachmentIds) > MAX_EMAIL_BYTES;
    }

    // ---------- merge fields ----------
    get missingTokens() {
        const found = new Set();
        for (const str of [this.subject, this.htmlBody]) {
            if (!str) continue;
            let m;
            TOKEN_RE.lastIndex = 0;
            while ((m = TOKEN_RE.exec(str)) !== null) found.add(m[1]);
        }
        return Array.from(found);
    }

    /** Fields to fill: the template's unknown details (stay visible while typing), plus any left in the text. */
    get fieldTokens() {
        return Array.from(new Set([...this.templateTokens, ...this.missingTokens]));
    }

    get hasMissingFields() {
        return this.fieldTokens.length > 0;
    }

    get missingFields() {
        return this.fieldTokens.map((t) => ({
            token: t,
            label: TOKEN_LABELS[t] || t.replace(/_/g, ' '),
            value: this.extraValues[t] || ''
        }));
    }

    handleMissingChange(event) {
        this.extraValues = { ...this.extraValues, [event.target.dataset.token]: event.detail.value };
        this.renderFromTemplate();
    }

    /** Re-builds subject and message from the template with the typed values, unless the user edited them. */
    renderFromTemplate() {
        const values = { ...(this.context?.mergeValues || {}), ...this.extraValues };
        if (this.rawSubject !== null && !this.subjectEdited) this.subject = this.fill(this.rawSubject, values);
        if (this.rawBody !== null && !this.bodyEdited) this.htmlBody = this.fill(this.rawBody, values);
    }

    /** On leaving a field: also fill the detail into a subject or message the user has edited. */
    applyMissingValues() {
        this.subject = this.fill(this.subject, this.extraValues);
        this.htmlBody = this.fill(this.htmlBody, this.extraValues);
    }

    fill(raw, values) {
        if (!raw) return raw || '';
        let out = raw;
        Object.keys(values || {}).forEach((k) => {
            if (values[k] && String(values[k]).trim()) out = out.split(`{!${k}}`).join(String(values[k]).trim());
        });
        return out;
    }

    // ---------- composer ----------
    openNewEmail() {
        this.resetComposer();
        const preferred = (this.context?.templates || []).find((t) => t.key === 'job_opportunity');
        if (preferred) this.applyTemplate(preferred.key);
        this.composerOpen = true;
    }

    openReply(ref) {
        const conv = (this.context?.conversations || []).find((c) => c.conversationRef === ref);
        this.resetComposer();
        this.selectedConversationRef = ref;
        const s = this.cleanSubject(conv?.subject);
        this.subject = s ? (/^re:/i.test(s) ? s : `Re: ${s}`) : '';
        this.htmlBody = `<p>Dear ${this.context?.mergeValues?.First_Name || 'Candidate'},</p><p><br/></p><p>Best regards,<br/>${this.context?.mergeValues?.Recruiter_Name || ''}</p>`;
        this.composerOpen = true;
    }

    closeComposer() {
        if (!this.isSending) this.resetComposer();
    }

    handleConversationChange(event) {
        const ref = event.detail.value;
        if (ref) {
            this.openReply(ref);
        } else {
            this.selectedConversationRef = '';
        }
    }

    handleRecipientChange(event) {
        this.recipientEmail = event.detail.value;
    }

    handleTemplateChange(event) {
        this.applyTemplate(event.detail.value);
    }

    applyTemplate(key) {
        this.selectedTemplateKey = key || '';
        const tpl = (this.context?.templates || []).find((t) => t.key === key);
        if (!tpl) {
            this.selectedTemplateLabel = 'Custom Message';
            return;
        }
        this.selectedTemplateLabel = tpl.label;
        const known = this.context?.mergeValues || {};
        this.rawSubject = this.selectedConversationRef ? null : this.fill(tpl.subject, known);
        this.rawBody = `<p>${this.fill(tpl.body, known).replace(/\n/g, '<br/>')}</p>`;
        this.subjectEdited = false;
        this.bodyEdited = false;
        const found = new Set();
        for (const str of [this.rawSubject, this.rawBody]) {
            if (!str) continue;
            let m;
            TOKEN_RE.lastIndex = 0;
            while ((m = TOKEN_RE.exec(str)) !== null) found.add(m[1]);
        }
        this.templateTokens = Array.from(found);
        this.renderFromTemplate();
    }

    handleSubjectChange(event) {
        if (event.detail.value !== this.subject) this.subjectEdited = true;
        this.subject = event.detail.value;
    }

    handleBodyChange(event) {
        const plain = (html) => (html || '').replace(/<[^>]+>/g, ' ').replace(/&nbsp;/g, ' ').replace(/\s+/g, ' ').trim();
        if (plain(event.detail.value) !== plain(this.htmlBody)) this.bodyEdited = true;
        this.htmlBody = event.detail.value;
    }

    handleAttachmentSelection(event) {
        const vals = event.detail.value || [];
        if (vals.length > 5) {
            this.showToast('Limit reached', 'You can attach up to 5 files.', 'warning');
            this.selectedAttachmentIds = vals.slice(0, 5);
            return;
        }
        if (this.selectedBytes(vals) > MAX_EMAIL_BYTES) {
            this.showToast('Attachments too big', `The files you ticked are ${formatMb(this.selectedBytes(vals))} together. An email can carry at most 10 MB.`, 'error');
            // keep the earlier choice; the checkbox group shows it again
            this.selectedAttachmentIds = [...this.selectedAttachmentIds];
            return;
        }
        this.selectedAttachmentIds = vals;
    }

    async handleFileUploadFinished(event) {
        const uploaded = (event.detail.files || []).map((f) => f.documentId).filter(Boolean);
        await this.loadContext();
        const byId = new Map((this.context?.availableFiles || []).map((f) => [f.documentId, f]));
        const big = uploaded.filter((id) => byId.get(id) && byId.get(id).sizeBytes > MAX_EMAIL_BYTES);
        if (big.length) {
            const names = big.map((id) => `${fileLabel(byId.get(id))} is ${formatMb(byId.get(id).sizeBytes)}`).join(', ');
            this.showToast('File too big to attach', `${names}. Files over 10 MB cannot be sent by email; share a link instead.`, 'error');
        }
        let next = Array.from(new Set([...this.selectedAttachmentIds, ...uploaded.filter((id) => !big.includes(id))])).slice(0, 5);
        while (next.length && this.selectedBytes(next) > MAX_EMAIL_BYTES) next = next.slice(0, -1);
        this.selectedAttachmentIds = next;
    }

    get plainText() {
        return (this.htmlBody || '').replace(/<[^>]+>/g, ' ').replace(/&nbsp;/g, ' ').replace(/\s+/g, ' ').trim();
    }

    get isSendDisabled() {
        return (
            this.isSending ||
            this.cannotSend ||
            !this.isValidEmail(this.recipientEmail) ||
            !this.subject?.trim() ||
            !this.plainText ||
            this.attachmentsTooBig ||
            this.missingTokens.length > 0
        );
    }

    async handleSend() {
        if (this.isSendDisabled) return;
        const ok = await LightningConfirm.open({
            label: 'Send email?',
            message: `Send "${this.subject.trim()}" to ${this.recipientEmail.trim()}?`,
            theme: 'default'
        });
        if (!ok) return;
        this.isSending = true;
        try {
            const payload = {
                accountId: this._recordId,
                conversationRef: this.selectedConversationRef || null,
                recipientEmail: this.recipientEmail.trim(),
                subject: this.subject.trim(),
                htmlBody: this.htmlBody,
                plainBody: this.plainText,
                templateName: this.selectedConversationRef ? 'Conversation Follow-Up' : this.selectedTemplateLabel,
                attachmentIds: this.selectedAttachmentIds,
                includeReplyLink: false,
                clientSubmissionKey: `CONN-${this._recordId}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`
            };
            const res = await sendCandidateConnectEmail({ payloadJson: JSON.stringify(payload) });
            if (res?.success) {
                this.showToast('Email sent', `Sent to ${payload.recipientEmail}. Replies will appear here and in Chatter.`, 'success');
                this.resetComposer();
                await this.loadContext();
                this.notifyChanged();
                this.dispatchEvent(new CustomEvent('messagesent'));
            } else {
                this.showToast('Email not sent', res?.message || 'Unable to send email.', 'error');
            }
        } catch (err) {
            this.showToast('Email not sent', this.extractError(err), 'error');
        } finally {
            this.isSending = false;
        }
    }

    // ---------- history ----------
    get historyFilterOptions() {
        const opts = [{ label: 'All emails', value: 'ALL' }];
        (this.context?.conversations || []).forEach((c) => {
            opts.push({ label: `${this.cleanSubject(c.subject) || 'Email'} (${c.status})`, value: c.conversationRef });
        });
        return opts;
    }

    handleHistoryFilter(event) {
        this.historyFilter = event.detail.value;
    }

    get historyItems() {
        const convByRef = {};
        (this.context?.conversations || []).forEach((c) => {
            convByRef[c.conversationRef] = c;
        });
        const fileNames = {};
        (this.context?.availableFiles || []).forEach((f) => {
            fileNames[f.documentId] = `${f.title}${f.extension ? '.' + f.extension : ''}`;
        });
        const msgs = (this.context?.messages || [])
            .filter((m) => this.historyFilter === 'ALL' || m.conversationRef === this.historyFilter)
            .slice()
            .reverse();
        const seenRefs = new Set();
        return msgs.map((m) => {
            const conv = convByRef[m.conversationRef];
            const latestOfConv = m.conversationRef && !seenRefs.has(m.conversationRef);
            if (m.conversationRef) seenRefs.add(m.conversationRef);
            const open = conv && !conv.isClosed;
            const canReply = Boolean(latestOfConv && open && !this.cannotSend);
            const canClose = Boolean(latestOfConv && open && this.context?.canClose);
            const failed = m.deliveryStatus === 'Failed';
            let badge = null;
            let badgeClass = '';
            if (failed) {
                badge = 'Not delivered';
                badgeClass = 'slds-theme_error slds-m-left_x-small';
            } else if (latestOfConv && conv) {
                badge = conv.isClosed ? 'Closed' : m.isInbound ? 'Replied' : 'Awaiting reply';
                badgeClass = conv.isClosed ? 'slds-m-left_x-small' : m.isInbound ? 'slds-theme_success slds-m-left_x-small' : 'slds-m-left_x-small';
            }
            const files = (m.attachmentIds || '')
                .split(',')
                .map((id) => id.trim())
                .filter(Boolean)
                .map((id) => fileNames[id] || 'File')
                .join(', ');
            const clean = this.stripQuoted(m.body || '');
            const expanded = Boolean(this.expanded[m.id]);
            return {
                ...m,
                subjectShort: this.cleanSubject(m.subject) || '(No subject)',
                summary: m.isInbound
                    ? `${this.context?.candidateName || 'Candidate'} replied`
                    : `${m.senderLabel || 'You'} sent an email to ${m.recipient || ''}`,
                cleanBody: clean,
                files,
                badge,
                badgeClass,
                canReply,
                canClose,
                hasMenu: canReply || canClose,
                expanded,
                chevron: expanded ? 'utility:chevrondown' : 'utility:chevronright',
                itemClass: `slds-timeline__item_expandable slds-timeline__item_email ${expanded ? 'slds-is-open' : ''}`
            };
        });
    }

    get hasHistory() {
        return this.historyItems.length > 0;
    }

    toggleItem(event) {
        event.preventDefault();
        const id = event.currentTarget.dataset.id;
        this.expanded = { ...this.expanded, [id]: !this.expanded[id] };
    }

    async handleItemAction(event) {
        const ref = event.currentTarget.dataset.ref;
        if (event.detail.value === 'reply') {
            this.openReply(ref);
            return;
        }
        if (event.detail.value === 'close') {
            const ok = await LightningConfirm.open({
                label: 'Close conversation?',
                message: 'Later replies to this email will still be saved, and the conversation will reopen.',
                theme: 'default'
            });
            if (!ok) return;
            this.isLoading = true;
            try {
                const msg = await closeConversation({ accountId: this._recordId, conversationRef: ref });
                this.showToast('Conversation closed', msg, 'success');
                await this.loadContext();
                this.notifyChanged();
            } catch (err) {
                this.showToast('Error', this.extractError(err), 'error');
            } finally {
                this.isLoading = false;
            }
        }
    }

    // ---------- helpers ----------
    /** Hides the technical [QB-1234] reference in what users see; it stays in the real email subject. */
    cleanSubject(s) {
        return (s || '').replace(/\s*\[QB-\d+\]\s*/g, ' ').replace(/^(sandbox:\s*)/i, '').replace(/\s+/g, ' ').trim();
    }

    /** Same rule as CandidateReplyChatterPoster.stripQuotedText: hide the quoted earlier email under a reply. */
    stripQuoted(s) {
        const lines = s.replace(/\r\n?/g, '\n').split('\n');
        let cut = -1;
        for (let i = 1; i < lines.length && cut < 0; i++) {
            const l = lines[i].trim();
            if (l.startsWith('>') || l.startsWith('-----Original Message') || l.startsWith('________________________________')) {
                cut = i;
            } else if (/^on /i.test(l)) {
                let win = '';
                for (let j = i; j < Math.min(lines.length, i + 4); j++) {
                    win += ' ' + lines[j].trim();
                    if (/wrote:$/i.test(lines[j].trim())) {
                        if (win.includes('@') || win.includes('<')) cut = i;
                        break;
                    }
                }
            } else if (/^from:/i.test(l)) {
                for (let j = i + 1; j < Math.min(lines.length, i + 5); j++) {
                    if (/^(sent|date):/i.test(lines[j].trim())) {
                        cut = i;
                        break;
                    }
                }
            }
        }
        return (cut < 0 ? lines : lines.slice(0, cut)).join('\n').trim();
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