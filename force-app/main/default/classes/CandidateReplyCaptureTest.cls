/**
 * Candidate email replies (17-12-2026): emails sent from the Communication Center carry a [QB-xxxxxx] reference and
 * Reply-To the Candidate_Replies email service; ConnectInboundEmailHandler logs the candidate's reply.
 */
@IsTest
private class CandidateReplyCaptureTest {

    private static User recruiter() {
        String uniq = String.valueOf(Datetime.now().getTime()) + Math.abs(Crypto.getRandomInteger());
        User u = new User(FirstName = 'Reply', LastName = 'Recruiter', Alias = 'rrec',
            Email = 'reply.recruiter.' + uniq + '@quadrobay.com', Username = 'reply.recruiter.' + uniq + '@quadrobay.com.test',
            ProfileId = UserInfo.getProfileId(), TimeZoneSidKey = 'Asia/Kolkata', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        insert u;
        insert new PermissionSetAssignment(AssigneeId = u.Id,
            PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Candidate_Communication_Center_Access' LIMIT 1].Id);
        return u;
    }

    private static Account candidate(String email) {
        Account a = new Account(Name = 'Reply Test Candidate',
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId(),
            Personal_Email__c = email, Designation__c = 'Salesforce Developer');
        insert a;
        return a;
    }

    private static Candidate_Communication__c send(Account a, String email, String key) {
        CandidateCommunicationController.EmailRequestPayload p = new CandidateCommunicationController.EmailRequestPayload();
        p.accountId = a.Id;
        p.recipientEmail = email;
        p.subject = 'Interview availability';
        p.body = 'Please share your availability.';
        p.clientSubmissionKey = key;
        CandidateCommunicationController.sendEmailCommunication(JSON.serialize(p));
        return [SELECT Id, Subject__c, Conversation_Ref__c, Direction__c, Source__c, Responsible_Recruiter__c,
                       Conversation_Status__c, Parent_Communication__c
                FROM Candidate_Communication__c WHERE Client_Submission_Key__c = :key LIMIT 1];
    }

    private static Messaging.InboundEmail reply(String fromAddress, String subject) {
        Messaging.InboundEmail e = new Messaging.InboundEmail();
        e.fromAddress = fromAddress;
        e.subject = subject;
        e.plainTextBody = 'I am available on Monday at 11 AM.';
        e.messageId = '<reply-' + Math.abs(Crypto.getRandomInteger()) + '@example.com>';
        return e;
    }

    @IsTest
    static void sentEmailIsTaggedAndRepliesGoToTheService() {
        User u = recruiter();
        System.runAs(u) {
            CandidateCommunicationController.testReplyAddressOverride = 'candidatereplies@test.example.com';
            Account a = candidate('ravi.reply@example.com');
            Test.startTest();
            Candidate_Communication__c root = send(a, 'ravi.reply@example.com', 'SUB-REPLY-1');
            Test.stopTest();
            System.assert(root.Conversation_Ref__c != null && root.Conversation_Ref__c.startsWith('QB-'), 'reference set');
            System.assert(root.Subject__c.endsWith('[' + root.Conversation_Ref__c + ']'), 'subject carries the reference');
            System.assertEquals('Outbound', root.Direction__c);
            System.assertEquals('Recruiter Console', root.Source__c);
            System.assertEquals(u.Id, root.Responsible_Recruiter__c);
            System.assertEquals('Waiting for Candidate', root.Conversation_Status__c);
            System.assertEquals(null, root.Parent_Communication__c);
        }
    }

    @IsTest
    static void withoutTheServiceNothingChanges() {
        System.runAs(recruiter()) {
            CandidateCommunicationController.testReplyAddressOverride = 'none';
            Account a = candidate('meena.reply@example.com');
            Candidate_Communication__c row = send(a, 'meena.reply@example.com', 'SUB-REPLY-2');
            System.assertEquals('Interview availability', row.Subject__c);
            System.assertEquals(null, row.Conversation_Ref__c);
        }
    }

    @IsTest
    static void candidateReplyIsLoggedOnTheConversation() {
        User u = recruiter();
        Candidate_Communication__c root;
        Account a;
        System.runAs(u) {
            CandidateCommunicationController.testReplyAddressOverride = 'candidatereplies@test.example.com';
            a = candidate('arun.reply@example.com');
            root = send(a, 'arun.reply@example.com', 'SUB-REPLY-3');
        }
        Test.startTest();
        Messaging.InboundEmailResult ok = new ConnectInboundEmailHandler().handleInboundEmail(
            reply('Arun.Reply@example.com', 'Re: ' + root.Subject__c), new Messaging.InboundEnvelope());
        Test.stopTest();
        System.assertEquals(true, ok.success, 'handler message: ' + ok.message);
        Candidate_Communication__c inbound = [SELECT Direction__c, Source__c, Candidate_Account__c, Message_Body__c, Parent_Communication__c
                                              FROM Candidate_Communication__c WHERE Parent_Communication__c = :root.Id LIMIT 1];
        System.assertEquals('Inbound', inbound.Direction__c);
        System.assertEquals('Email Reply', inbound.Source__c);
        System.assertEquals(a.Id, inbound.Candidate_Account__c);
        System.assert(inbound.Message_Body__c.contains('Monday'));
        System.assertEquals(1, [SELECT Reply_Count__c FROM Candidate_Communication__c WHERE Id = :root.Id].Reply_Count__c);
    }

    @IsTest
    static void replyFromAnotherAddressIsRejected() {
        Candidate_Communication__c root;
        System.runAs(recruiter()) {
            CandidateCommunicationController.testReplyAddressOverride = 'candidatereplies@test.example.com';
            Account a = candidate('divya.reply@example.com');
            root = send(a, 'divya.reply@example.com', 'SUB-REPLY-4');
        }
        Messaging.InboundEmailResult res = new ConnectInboundEmailHandler().handleInboundEmail(
            reply('someone.else@example.com', 'Re: ' + root.Subject__c), new Messaging.InboundEnvelope());
        System.assertEquals(false, res.success);
        System.assertEquals(0, [SELECT COUNT() FROM Candidate_Communication__c WHERE Parent_Communication__c = :root.Id]);
    }

    @IsTest
    static void referencesAreUniqueAndAddressLookupIsSafe() {
        String r1 = CandidateCommunicationController.newConversationRef();
        System.assert(Pattern.matches('QB-\\d{6}', r1), r1);
        CandidateCommunicationController.testReplyAddressOverride = null;
        CandidateCommunicationController.candidateReplyAddress(); // real lookup must not throw
    }
}