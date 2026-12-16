@IsTest
private class InterviewTranscriptServiceTest {

    private class WhisperMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            res.setHeader('Content-Type', 'application/json');
            res.setBody('{"text":"Interviewer: What is Salesforce. What is Apex. Candidate: Apex is a language."}');
            return res;
        }
    }

    @IsTest
    static void testConfigAndAudioChunkTranscription() {
        Map<String, Object> initial = InterviewTranscriptService.getTranscriptConfigStatus();
        System.assertEquals(false, initial.get('hasApiKey'));

        InterviewTranscriptService.saveTranscriptConfig('gsk_test_key_123', null, null);
        Map<String, Object> afterSave = InterviewTranscriptService.getTranscriptConfigStatus();
        System.assertEquals(true, afterSave.get('hasApiKey'));

        Test.setMock(HttpCalloutMock.class, new WhisperMock());
        Test.startTest();
        String txt = InterviewTranscriptService.transcribeAudioChunk(
            EncodingUtil.base64Encode(Blob.valueOf('RIFF_MOCK_WAV')),
            'interview_part1.wav'
        );
        Test.stopTest();

        System.assert(txt.contains('What is Salesforce'));
    }

    @IsTest
    static void testProcessTranscriptAndAutoSaveFormatsAndMatches() {
        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Id clientRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Direct_Customers').getRecordTypeId();
        Account clientAcc = new Account(Name = 'Acme Client Pvt Ltd', RecordTypeId = clientRt);
        Account cand = new Account(Name = 'Test Candidate', Type = 'Candidate', RecordTypeId = candRt);
        insert new List<Account>{ clientAcc, cand };

        Opportunity opp = new Opportunity(
            Name = 'Salesforce Developer',
            StageName = 'Internal Eval',
            CloseDate = Date.today().addDays(15),
            AccountId = clientAcc.Id
        );
        insert opp;

        String vtt = 'WEBVTT\n\n1\n00:00:01.000 --> 00:00:05.000\n<v Interviewer>What is Salesforce. What is Apex.</v>\n';

        Test.startTest();
        InterviewTranscriptService.TranscriptResult res = InterviewTranscriptService.processTranscriptAndAutoSave(
            vtt,
            'Test_Candidate_Salesforce_Developer.mp4',
            null,
            null,
            null
        );
        Test.stopTest();

        System.assertNotEquals(null, res.recordId);
        System.assertEquals(cand.Id, res.candidateId);
        System.assertEquals(opp.Id, res.opportunityId);
        System.assertEquals(2, res.questionCount);
        System.assertEquals('What is Salesforce?', res.questions[0]);
        System.assertEquals('What is Apex?', res.questions[1]);
        System.assertEquals('<ol><li>What is Salesforce?</li><li>What is Apex?</li></ol>', res.questionsHtml);

        Interview_Question__c saved = [
            SELECT Candidate_Name__c, Opportunity_Name__c, Interview_Date__c, Interview_Questions__c, Question__c
            FROM Interview_Question__c
            WHERE Id = :res.recordId
        ];
        System.assertEquals(cand.Id, saved.Candidate_Name__c);
        System.assertEquals(opp.Id, saved.Opportunity_Name__c);
        System.assert(saved.Interview_Questions__c.contains('<li>What is Apex?</li>'));
        System.assert(saved.Question__c.contains('2. What is Apex?'));
    }

    @IsTest
    static void testQuestionControllersAndRelatedOpp() {
        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Id clientRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Direct_Customers').getRecordTypeId();
        Account clientAcc = new Account(Name = 'Beta Corp', RecordTypeId = clientRt);
        Account cand = new Account(Name = 'Priya Candidate', Type = 'Candidate', RecordTypeId = candRt);
        insert new List<Account>{ clientAcc, cand };

        Opportunity opp = new Opportunity(
            Name = 'LWC Architect',
            StageName = 'Internal Eval',
            CloseDate = Date.today().addDays(10),
            AccountId = clientAcc.Id
        );
        insert opp;

        Test.startTest();
        InterviewQuestionController.saveInterviewQuestions(
            cand.Id,
            opp.Id,
            Date.today(),
            new List<String>{ 'What is LWC?' }
        );
        insert new Interview_Question__c(
            Candidate_Name__c = cand.Id,
            Opportunity_Name__c = opp.Id,
            Interview_Date__c = Date.today(),
            Interview_Questions__c = '<ol><li>What is Shadow DOM?</li></ol>'
        );

        List<InterviewQuestionController.QuestionEntry> mgrRows = InterviewQuestionController.getInterviewQuestionRecords(opp.Id);
        List<InterviewQuestionController.QuestionEntry> allRows = InterviewQuestionController.getInterviewQuestionRecords(null);
        List<String> oppPlain = InterviewQuestionRelatedOpp.getInterviewQuestions(opp.Id);
        List<InterviewQuestionRelatedOpp.OppQuestionItem> oppDetails = InterviewQuestionRelatedOpp.getInterviewQuestionDetails(opp.Id);
        Test.stopTest();

        System.assertEquals(2, mgrRows.size());
        System.assert(allRows.size() >= 2);
        System.assertEquals(2, oppPlain.size());
        System.assertEquals(2, oppDetails.size());
        System.assertEquals(0, InterviewQuestionRelatedOpp.getInterviewQuestions(null).size());
        System.assertEquals(0, InterviewQuestionRelatedOpp.getInterviewQuestionDetails(null).size());
    }

    private class GroqChatMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            res.setHeader('Content-Type', 'application/json');
            res.setBody('{"choices":[{"message":{"content":"{\\"candidateName\\":\\"Arun Kumar\\",\\"opportunityName\\":\\"Senior Salesforce\\",\\"interviewDate\\":\\"2026-12-14\\",\\"questions\\":[\\"What is Salesforce?\\"]}"}}]}');
            return res;
        }
    }

    @IsTest
    static void testGroqFallbackExtraction() {
        InterviewTranscriptService.saveTranscriptConfig('gsk_test_key_123', null, null);
        Test.setMock(HttpCalloutMock.class, new GroqChatMock());
        Test.startTest();
        String jsonOut = InterviewTranscriptService.extractWithGroqFallback(
            'Interviewer: What is Salesforce.',
            new CalloutException('No active template version')
        );
        Test.stopTest();
        System.assert(jsonOut.contains('What is Salesforce?'));
    }
}