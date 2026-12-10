public with sharing class InterviewQuestionController {

    public class QuestionEntry {
        @AuraEnabled public Id id;
        @AuraEnabled public String candidateName;
        @AuraEnabled public Id candidateId;
        @AuraEnabled public String opportunityName;
        @AuraEnabled public Id opportunityId;
        @AuraEnabled public Date interviewDate;
        @AuraEnabled public String questionsHtml;
        @AuraEnabled public String plainQuestion;
        @AuraEnabled public Datetime createdDate;
    }

    @AuraEnabled
    public static void saveInterviewQuestions(Id candidateId, Id opportunityId, Date interviewDate, List<String> questions) {
        List<Interview_Question__c> records = new List<Interview_Question__c>();

        for (String q : questions) {
            Interview_Question__c rec = new Interview_Question__c();
            rec.Candidate_Name__c = candidateId;
            rec.Opportunity_Name__c = opportunityId;
            rec.Interview_Date__c = interviewDate;
            rec.Question__c = q;
            records.add(rec);
        }

        if (!records.isEmpty()) {
            insert records;
        }
    }

    /** Returns saved Interview_Question__c records (scoped to opportunityId when provided, or most recent). */
    @AuraEnabled(cacheable=true)
    public static List<QuestionEntry> getInterviewQuestionRecords(Id opportunityId) {
        List<Interview_Question__c> rows = opportunityId != null
            ? [
                SELECT Id, Candidate_Name__c, Candidate_Name__r.Name, Opportunity_Name__c, Opportunity_Name__r.Name,
                       Interview_Date__c, Interview_Questions__c, Question__c, CreatedDate
                FROM Interview_Question__c
                WHERE Opportunity_Name__c = :opportunityId
                ORDER BY Interview_Date__c DESC NULLS LAST, CreatedDate DESC
                LIMIT 50
            ]
            : [
                SELECT Id, Candidate_Name__c, Candidate_Name__r.Name, Opportunity_Name__c, Opportunity_Name__r.Name,
                       Interview_Date__c, Interview_Questions__c, Question__c, CreatedDate
                FROM Interview_Question__c
                ORDER BY CreatedDate DESC
                LIMIT 50
            ];

        List<QuestionEntry> out = new List<QuestionEntry>();
        for (Interview_Question__c r : rows) {
            QuestionEntry e = new QuestionEntry();
            e.id = r.Id;
            e.candidateId = r.Candidate_Name__c;
            e.candidateName = r.Candidate_Name__r != null ? r.Candidate_Name__r.Name : null;
            e.opportunityId = r.Opportunity_Name__c;
            e.opportunityName = r.Opportunity_Name__r != null ? r.Opportunity_Name__r.Name : null;
            e.interviewDate = r.Interview_Date__c;
            e.questionsHtml = String.isNotBlank(r.Interview_Questions__c)
                ? r.Interview_Questions__c
                : (String.isNotBlank(r.Question__c) ? '<p>' + r.Question__c.escapeHtml4() + '</p>' : '');
            e.plainQuestion = r.Question__c;
            e.createdDate = r.CreatedDate;
            out.add(e);
        }
        return out;
    }
}