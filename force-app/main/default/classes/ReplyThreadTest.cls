@IsTest
private class ReplyThreadTest {

    static Account candidate() {
        Account a = new Account(Name = 'Thread Candidate', Personal_Email__c = 'thread@example.com',
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId());
        insert a;
        return a;
    }

    static Candidate_Communication__c root(Account a, String subject) {
        Candidate_Communication__c c = new Candidate_Communication__c(Candidate_Account__c = a.Id, Channel__c = 'Email',
            Direction__c = 'Outbound', Source__c = 'Recruiter Console', Recipient__c = a.Personal_Email__c,
            Subject__c = subject, Message_Body__c = 'Hello', Sent_Date__c = Datetime.now(), Delivery_Status__c = 'Sent',
            Conversation_Ref__c = 'QB-900001', Conversation_Status__c = 'Waiting for Candidate');
        insert c;
        return c;
    }

    static void inbound(Account a, Candidate_Communication__c r, String msgId) {
        insert new Candidate_Communication__c(Candidate_Account__c = a.Id, Parent_Communication__c = r.Id,
            Conversation_Ref__c = 'QB-900001', Channel__c = 'Email', Direction__c = 'Inbound', Source__c = 'Email Reply',
            Recipient__c = a.Personal_Email__c,
            Subject__c = 'Re: x', Message_Body__c = 'Yes', Sent_Date__c = Datetime.now(), Delivery_Status__c = 'Delivered',
            Conversation_Status__c = 'Waiting for Recruiter', Email_Message_Id__c = msgId);
    }

    @IsTest
    static void followUpKeepsTheFirstSubjectAndRepliesToTheLastEmail() {
        Account a = candidate();
        Candidate_Communication__c r = root(a, '[QB-900001] Exciting Opportunity: Analyst');
        inbound(a, r, '<first@mail.example.com>');
        inbound(a, r, 'second@mail.example.com');
        ConnectConversationService.ThreadHeaders t = ConnectConversationService.threadHeaders(r.Id, 'QB-900001');
        System.assertEquals('[QB-900001] Exciting Opportunity: Analyst', t.subject);
        System.assertEquals('<second@mail.example.com>', t.inReplyTo);
        System.assertEquals('<first@mail.example.com> <second@mail.example.com>', t.references);
    }

    @IsTest
    static void conversationWithoutRepliesHasNoReplyHeaders() {
        Account a = candidate();
        Candidate_Communication__c r = root(a, 'Exciting Opportunity: Analyst');
        ConnectConversationService.ThreadHeaders t = ConnectConversationService.threadHeaders(r.Id, 'QB-900001');
        System.assertEquals('[QB-900001] Exciting Opportunity: Analyst', t.subject, 'reference added when missing');
        System.assertEquals(null, t.inReplyTo);
        System.assertEquals(null, t.references);
    }

    @IsTest
    static void referencesKeepOnlyTheLastTen() {
        Account a = candidate();
        Candidate_Communication__c r = root(a, '[QB-900001] Subject');
        for (Integer i = 1; i <= 12; i++) inbound(a, r, '<m' + i + '@example.com>');
        ConnectConversationService.ThreadHeaders t = ConnectConversationService.threadHeaders(r.Id, 'QB-900001');
        System.assertEquals(10, t.references.split(' ').size());
        System.assertEquals('<m12@example.com>', t.inReplyTo);
    }
}