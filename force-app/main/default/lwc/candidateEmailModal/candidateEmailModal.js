import { api } from 'lwc';
import LightningModal from 'lightning/modal';

/** Popup used by the Candidate contact card's "Write an email" button (17-12-2026). */
export default class CandidateEmailModal extends LightningModal {
    @api recordId;
    // 18-12-2026: when set (Recruiter inbox › Reply), the composer opens as a reply in this conversation
    @api conversationRef;

    handleSent() {
        this.close('sent');
    }
}