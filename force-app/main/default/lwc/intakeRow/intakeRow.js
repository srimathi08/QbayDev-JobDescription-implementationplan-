import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import completeReview from '@salesforce/apex/IntakeController.completeReview';
import attachToExisting from '@salesforce/apex/IntakeController.attachToExisting';
import retryIntake from '@salesforce/apex/IntakeController.retryIntake';
import resendAsJd from '@salesforce/apex/IntakeController.resendAsJd';
import resolveJdDuplicate from '@salesforce/apex/IntakeController.resolveJdDuplicate';
import provideClientName from '@salesforce/apex/IntakeController.provideClientName';

const LOOK = {
    Completed: 'success',
    Duplicate: 'warning',
    'Needs Review': 'review',
    Rejected: 'error',
    Failed: 'error'
};

/** One intake (one file) with its result, links and the actions the recruiter can take. */
/** 22-12-2026 (DEF-10): the icon follows the file type (Word, image, text ...), not always PDF. */
const ICONS = { pdf: 'doctype:pdf', doc: 'doctype:word', docx: 'doctype:word', rtf: 'doctype:word', png: 'doctype:image', jpg: 'doctype:image',
    jpeg: 'doctype:image', gif: 'doctype:image', heic: 'doctype:image', webp: 'doctype:image', txt: 'doctype:txt', csv: 'doctype:csv',
    xls: 'doctype:excel', xlsx: 'doctype:excel', zip: 'doctype:zip', msg: 'doctype:unknown', eml: 'doctype:unknown',
    ogg: 'doctype:audio', mp3: 'doctype:audio', m4a: 'doctype:audio' };
export function fileIconFor(name) {
    const n = (name || '').toLowerCase().trim();
    const ext = n.includes('.') ? n.substring(n.lastIndexOf('.') + 1) : n;
    return ICONS[ext] || (n ? 'doctype:unknown' : 'doctype:pdf');
}

export default class IntakeRow extends LightningElement {
    @api row;
    @api showMeta = false;

    showForm = false;
    busy = false;
    email = '';
    phone = '';
    linkedIn = '';
    clientName = '';

    get look() {
        return LOOK[this.row.status] || 'info';
    }
    get boxClass() {
        return `row row-${this.look}`;
    }
    get badgeClass() {
        return `qb-pill qb-pill-${this.look}`;
    }
    get statusLabel() {
        return this.isRunning ? this.waitingText : this.row.status;
    }
    get hasLinks() {
        return !!(this.accountUrl || this.opportunityUrl || this.jobDescriptionUrl);
    }
    get isRunning() {
        return !this.row.isFinal;
    }
    get waitingText() {
        if (this.row.status !== 'Queued') {
            return 'Reading';
        }
        // Files of one upload are read one after another
        if (this.row.batchTotal > 1 && this.row.batchPosition) {
            return `Waiting, file ${this.row.batchPosition} of ${this.row.batchTotal}`;
        }
        return 'Waiting to be read';
    }
    get fileIcon() {
        return fileIconFor(this.row.fileName);
    }
    get metaText() {
        if (!this.showMeta) {
            return '';
        }
        const parts = [];
        if (this.row.channel) {
            parts.push(this.row.channel === 'UI Upload' ? 'Upload' : this.row.channel);
        }
        if (this.row.createdByName) {
            parts.push(this.row.createdByName);
        }
        if (this.row.createdDate) {
            parts.push(
                new Date(this.row.createdDate).toLocaleString(undefined, {
                    day: '2-digit',
                    month: 'short',
                    hour: '2-digit',
                    minute: '2-digit'
                })
            );
        }
        return parts.join(' · ');
    }
    get isResume() {
        return this.row.requestedType !== 'Job Description';
    }
    get accountUrl() {
        return this.row.accountId ? `/${this.row.accountId}` : null;
    }
    get accountLabel() {
        return `${this.isResume ? 'Candidate' : 'Client'}: ${this.row.accountName}`;
    }
    get opportunityUrl() {
        return this.row.opportunityId ? `/${this.row.opportunityId}` : null;
    }
    get jobDescriptionUrl() {
        return this.row.jobDescriptionId ? `/${this.row.jobDescriptionId}` : null;
    }
    /**
     * CM-NAV (15-12-2026): inside Candidate Matching the page opens the record in the tab (Candidate 360, Job 360 or
     * the details panel) and cancels this event; anywhere else (Qbay Home) nobody cancels it and the link opens the
     * record page in a new browser tab, as before.
     */
    openRecord(event) {
        const recordId = event.currentTarget.dataset.id;
        if (!recordId) return;
        const ask = new CustomEvent('openrecord', { detail: { recordId }, bubbles: true, composed: true, cancelable: true });
        this.dispatchEvent(ask);
        if (ask.defaultPrevented) event.preventDefault();
    }
    get hasActions() {
        return this.row.canReview || this.row.canAttach || this.row.canRetry || this.row.canChooseJd || this.row.canResendAsJd;
    }
    get reviewLabel() {
        return this.row.status === 'Duplicate' ? 'Different person? Add contact details' : 'Add contact details';
    }
    get reviewVariant() {
        return this.row.status === 'Needs Review' ? 'brand' : 'neutral';
    }

    toggleForm() {
        this.showForm = !this.showForm;
    }
    handleEmail(e) {
        this.email = e.target.value;
    }
    handlePhone(e) {
        this.phone = e.target.value;
    }
    handleLinkedIn(e) {
        this.linkedIn = e.target.value;
    }

    async handleContinue() {
        if (!this.email && !this.phone && !this.linkedIn) {
            this.toast('Contact details needed', 'Please enter an email, a phone number or a LinkedIn profile.', 'warning');
            return;
        }
        await this.run(
            () =>
                completeReview({
                    serviceId: this.row.serviceId,
                    email: this.email,
                    phone: this.phone,
                    linkedIn: this.linkedIn
                }),
            true
        );
    }

    async handleAttach() {
        await this.run(() => attachToExisting({ serviceId: this.row.serviceId }), false);
    }

    async handleUseExistingOpp() {
        await this.run(() => resolveJdDuplicate({ serviceId: this.row.serviceId, useExisting: true }), false);
    }

    async handleCreateNewOpp() {
        await this.run(() => resolveJdDuplicate({ serviceId: this.row.serviceId, useExisting: false }), false);
    }

    handleClientName(e) {
        this.clientName = e.target.value;
    }

    async handleClientContinue() {
        if (!this.clientName || this.clientName.trim().length < 2) {
            this.toast('Client name needed', 'Please type the client (company) name.', 'warning');
            return;
        }
        await this.run(() => provideClientName({ serviceId: this.row.serviceId, clientName: this.clientName }), false);
    }

    /** CM-MSG-1 (15-12-2026): a resume upload rejected because it looks like a JD is read again as a JD (no new upload). */
    async handleResendAsJd() {
        await this.run(() => resendAsJd({ serviceId: this.row.serviceId }), false);
    }
    async handleRetry() {
        await this.run(() => retryIntake({ serviceId: this.row.serviceId }), false);
    }

    async run(call, closeForm) {
        this.busy = true;
        try {
            const updated = await call();
            if (closeForm) {
                this.showForm = false;
            }
            const variant = updated.status === 'Completed' ? 'success' : updated.status === 'Duplicate' ? 'warning' : 'info';
            this.toast(`${updated.fileName}: ${updated.status}`, updated.message || '', variant);
            this.dispatchEvent(new CustomEvent('rowchange', { detail: updated, bubbles: true, composed: true }));
        } catch (e) {
            this.toast('Could not complete', this.errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }

    errorText(e) {
        if (e && e.body) {
            if (Array.isArray(e.body)) {
                return e.body.map((b) => b.message).join(', ');
            }
            if (e.body.message) {
                return e.body.message;
            }
        }
        return (e && e.message) || 'Unknown error';
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}