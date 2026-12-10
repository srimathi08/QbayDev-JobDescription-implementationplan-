import { LightningElement } from 'lwc';

/**
 * 10-12-2026 (U): Upload & inbox in the Q Sales utility bar: drop resumes and job descriptions from any
 * standard page and follow them in the inbox. The same components as Candidate Matching > Upload & inbox.
 */
export default class CmUtilityUpload extends LightningElement {
    handleUploaded() {
        const inbox = this.template.querySelector('c-intake-inbox');
        if (inbox) inbox.refresh();
    }
}
