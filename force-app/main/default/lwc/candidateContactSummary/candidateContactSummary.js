import { LightningElement, api } from 'lwc';
import getConnectContext from '@salesforce/apex/ConnectConversationService.getConnectContext';
import CandidateEmailModal from 'c/candidateEmailModal';

/** Left-column summary of email contact with the candidate (17-12-2026). Read-only; uses ConnectConversationService. */
export const CHANGED_EVENT = 'qb_candidate_conversations_changed';

export default class CandidateContactSummary extends LightningElement {
    _recordId;
    context;
    isLoading = false;
    loadError = null;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        if (value !== this._recordId) {
            this._recordId = value;
            if (value) this.load();
        }
    }

    connectedCallback() {
        this._onChanged = (e) => {
            if (!e.detail || e.detail.recordId === this._recordId) this.load(true);
        };
        window.addEventListener(CHANGED_EVENT, this._onChanged);
    }

    disconnectedCallback() {
        window.removeEventListener(CHANGED_EVENT, this._onChanged);
    }

    async load(quiet) {
        if (!quiet) this.isLoading = true;
        this.loadError = null;
        try {
            this.context = await getConnectContext({ accountId: this._recordId });
        } catch (err) {
            this.loadError = (err && err.body && err.body.message) || 'Could not load contact details.';
        } finally {
            this.isLoading = false;
        }
    }

    get status() {
        const c = this.context;
        if (!c) return null;
        if (c.doNotContact) return { label: 'Do not contact', badgeClass: 'slds-theme_error' };
        if (c.emailOptedOut) return { label: 'Opted out of email', badgeClass: 'slds-theme_warning' };
        if (!c.candidateEmail) return { label: 'No email address', badgeClass: 'slds-theme_warning' };
        if (!c.connectEnabled) return { label: 'Email turned off', badgeClass: 'slds-theme_warning' };
        return { label: 'Can be contacted', badgeClass: 'slds-theme_success' };
    }

    get conversations() {
        return this.context?.conversations || [];
    }

    get messages() {
        return this.context?.messages || [];
    }

    get awaitingCount() {
        return this.conversations.filter((c) => !c.isClosed && c.status === 'Waiting for Candidate').length;
    }

    /** 18-12-2026: the candidate replied and no recruiter has answered yet. */
    get needsReply() {
        return this.conversations.some((c) => !c.isClosed && c.status === 'Waiting for Recruiter');
    }

    get repliedCount() {
        return this.conversations.filter((c) => (c.replyCount || 0) > 0).length;
    }

    get sentCount() {
        return this.messages.filter((m) => m.isOutbound && m.deliveryStatus !== 'Failed').length;
    }

    latest(filterFn) {
        let best = null;
        this.messages.filter(filterFn).forEach((m) => {
            if (m.sentDate && (!best || new Date(m.sentDate) > new Date(best.sentDate))) best = m;
        });
        return best;
    }

    get lastSent() {
        return this.latest((m) => m.isOutbound && m.deliveryStatus !== 'Failed')?.sentDate || null;
    }

    get lastReply() {
        return this.latest((m) => m.isInbound)?.sentDate || null;
    }

    get recruiterName() {
        const last = this.latest(() => true);
        return last?.responsibleRecruiterName || '—';
    }

    get latestReplyText() {
        const m = this.latest((x) => x.isInbound);
        if (!m || !m.body) return null;
        const t = this.stripQuoted(m.body).replace(/\s+/g, ' ').trim();
        return t.length > 160 ? `${t.slice(0, 160)}…` : t;
    }

    get noEmailsYet() {
        return this.messages.length === 0;
    }

    get cannotSend() {
        const c = this.context;
        return !c || !c.connectEnabled || !c.canSend || c.doNotContact || c.emailOptedOut || !c.candidateEmail;
    }

    async handleWrite() {
        await CandidateEmailModal.open({ size: 'medium', label: 'Email', recordId: this._recordId });
        this.load(true);
    }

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
        const kept = (cut < 0 ? lines : lines.slice(0, cut)).join('\n');
        return kept.replace(/^\[Candidate reply\][^\n]*\n?Message:\s*/i, '');
    }
}