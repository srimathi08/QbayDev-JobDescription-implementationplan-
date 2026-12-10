public class InterviewQuestionRelatedOpp {

    public class OppQuestionItem {
        @AuraEnabled public Id id;
        @AuraEnabled public String candidateName;
        @AuraEnabled public Date interviewDate;
        @AuraEnabled public String questionsHtml;
        @AuraEnabled public String plainText;
    }

    @AuraEnabled(cacheable=true)
    public static List<String> getInterviewQuestions(Id opportunityId) {
        List<String> questionTexts = new List<String>();

        if (opportunityId == null) {
            return questionTexts;
        }

        List<Interview_Question__c> questions = [
            SELECT Question__c, Interview_Questions__c
            FROM Interview_Question__c
            WHERE Opportunity_Name__c = :opportunityId
            ORDER BY Interview_Date__c DESC NULLS LAST, CreatedDate DESC
        ];

        for (Interview_Question__c q : questions) {
            if (String.isNotBlank(q.Question__c)) {
                questionTexts.add(q.Question__c);
            } else if (String.isNotBlank(q.Interview_Questions__c)) {
                questionTexts.add(q.Interview_Questions__c.stripHtmlTags());
            }
        }

        return questionTexts;
    }

    @AuraEnabled(cacheable=true)
    public static List<OppQuestionItem> getInterviewQuestionDetails(Id opportunityId) {
        List<OppQuestionItem> out = new List<OppQuestionItem>();
        if (opportunityId == null) return out;

        for (Interview_Question__c q : [
            SELECT Id, Candidate_Name__r.Name, Interview_Date__c, Interview_Questions__c, Question__c
            FROM Interview_Question__c
            WHERE Opportunity_Name__c = :opportunityId
            ORDER BY Interview_Date__c DESC NULLS LAST, CreatedDate DESC
        ]) {
            OppQuestionItem item = new OppQuestionItem();
            item.id = q.Id;
            item.candidateName = q.Candidate_Name__r != null ? q.Candidate_Name__r.Name : null;
            item.interviewDate = q.Interview_Date__c;
            item.plainText = q.Question__c;
            item.questionsHtml = String.isNotBlank(q.Interview_Questions__c)
                ? q.Interview_Questions__c
                : (String.isNotBlank(q.Question__c) ? '<p>' + q.Question__c.escapeHtml4() + '</p>' : '');
            out.add(item);
        }
        return out;
    }
}