@IsTest
private class CandidateFlowEmailSenderTest {

    static Account candidate(String email) {
        Account a = new Account(Name = 'Flow Email Candidate', Personal_Email__c = email,
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId());
        insert a;
        return a;
    }

    static CandidateFlowEmailSender.Request req(Id accId, String email) {
        CandidateFlowEmailSender.Request r = new CandidateFlowEmailSender.Request();
        r.accountId = accId;
        r.recipientEmail = email;
        r.subject = 'Interview Round 1: Java Developer';
        r.htmlBody = '<p>Hello, your interview is <b>Monday</b>.</p>';
        r.templateName = 'Interview Invitation';
        return r;
    }

    @IsTest
    static void taggedEmailIsLoggedAsConversationRoot() {
        Account a = candidate('flow.email@example.com');
        CandidateFlowEmailSender.testReplyAddressOverride = 'candidatereplies@example.com';
        Test.startTest();
        List<CandidateFlowEmailSender.Result> res = CandidateFlowEmailSender.send(
            new List<CandidateFlowEmailSender.Request>{ req(a.Id, ' Flow.Email@example.com ') });
        Test.stopTest();
        String ref = res[0].conversationRef;
        System.assert(ref != null && ref.startsWith('QB-'), 'ref: ' + ref);
        System.assertEquals(1, CandidateFlowEmailSender.emailsSentInTest);
        Candidate_Communication__c log = [SELECT Subject__c, Recipient__c, Direction__c, Conversation_Status__c, Message_Body__c, Template_Name__c
            FROM Candidate_Communication__c WHERE Conversation_Ref__c = :ref];
        System.assertEquals('Interview Round 1: Java Developer [' + ref + ']', log.Subject__c);
        System.assertEquals('flow.email@example.com', log.Recipient__c);
        System.assertEquals('Outbound', log.Direction__c);
        System.assertEquals('Waiting for Candidate', log.Conversation_Status__c);
        System.assert(!log.Message_Body__c.contains('<'), 'plain text body: ' + log.Message_Body__c);
        System.assertEquals(1, [SELECT COUNT() FROM EmailMessage WHERE RelatedToId = :a.Id AND Incoming = false]);
    }

    @IsTest
    static void replyToTheTaggedEmailIsCaptured() {
        Account a = candidate('flow.reply@example.com');
        CandidateFlowEmailSender.testReplyAddressOverride = 'candidatereplies@example.com';
        String ref = CandidateFlowEmailSender.send(new List<CandidateFlowEmailSender.Request>{ req(a.Id, 'flow.reply@example.com') })[0].conversationRef;

        Messaging.InboundEmail email = new Messaging.InboundEmail();
        email.fromAddress = 'flow.reply@example.com';
        email.subject = 'RE: Interview Round 1: Java Developer [' + ref + ']';
        email.plainTextBody = 'Monday works for me.';
        Messaging.InboundEnvelope env = new Messaging.InboundEnvelope();
        env.fromAddress = 'flow.reply@example.com';
        Test.startTest();
        Messaging.InboundEmailResult r = new ConnectInboundEmailHandler().handleInboundEmail(email, env);
        Test.stopTest();
        System.assertEquals(true, r.success, 'handler message: ' + r.message);
        System.assertEquals(1, [SELECT COUNT() FROM Candidate_Communication__c
            WHERE Candidate_Account__c = :a.Id AND Direction__c = 'Inbound' AND Source__c = 'Email Reply' AND Conversation_Ref__c = :ref]);
    }

    @IsTest
    static void withoutTheServiceItSendsLikeBefore() {
        Account a = candidate('flow.plain@example.com');
        CandidateFlowEmailSender.testReplyAddressOverride = 'none';
        List<CandidateFlowEmailSender.Result> res = CandidateFlowEmailSender.send(
            new List<CandidateFlowEmailSender.Request>{ req(a.Id, 'flow.plain@example.com') });
        System.assertEquals(null, res[0].conversationRef);
        Candidate_Communication__c log = [SELECT Subject__c, Conversation_Status__c FROM Candidate_Communication__c WHERE Candidate_Account__c = :a.Id];
        System.assertEquals('Interview Round 1: Java Developer', log.Subject__c);
        System.assertEquals('Sent', log.Conversation_Status__c);
    }

    @IsTest
    static void bulkSendGetsUniqueRefsAndMissingDataFails() {
        Account a = candidate('flow.bulk@example.com');
        CandidateFlowEmailSender.testReplyAddressOverride = 'candidatereplies@example.com';
        List<CandidateFlowEmailSender.Request> reqs = new List<CandidateFlowEmailSender.Request>();
        for (Integer i = 0; i < 5; i++) reqs.add(req(a.Id, 'flow.bulk@example.com'));
        Set<String> refs = new Set<String>();
        for (CandidateFlowEmailSender.Result r : CandidateFlowEmailSender.send(reqs)) refs.add(r.conversationRef);
        System.assertEquals(5, refs.size());

        CandidateFlowEmailSender.Request bad = req(a.Id, '  ');
        try {
            CandidateFlowEmailSender.send(new List<CandidateFlowEmailSender.Request>{ bad });
            System.assert(false, 'expected an error');
        } catch (CandidateFlowEmailSender.SendException e) {
            System.assert(e.getMessage().contains('required'));
        }
    }

    @IsTest
    static void realServiceLookupIsSafe() {
        Account a = candidate('flow.lookup@example.com');
        List<CandidateFlowEmailSender.Result> res = CandidateFlowEmailSender.send(
            new List<CandidateFlowEmailSender.Request>{ req(a.Id, 'flow.lookup@example.com') });
        System.assertEquals(1, res.size());
    }
}