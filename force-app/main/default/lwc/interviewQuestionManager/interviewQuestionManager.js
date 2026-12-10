import { LightningElement, api, track, wire } from 'lwc';
import getInterviewQuestionRecords from '@salesforce/apex/InterviewQuestionController.getInterviewQuestionRecords';

export default class InterviewQuestionManager extends LightningElement {
    @api recordId;
    @track records = [];

    @wire(getInterviewQuestionRecords, { opportunityId: '$recordId' })
    wiredQuestions({ data }) {
        if (data) {
            this.records = data;
        }
    }
}