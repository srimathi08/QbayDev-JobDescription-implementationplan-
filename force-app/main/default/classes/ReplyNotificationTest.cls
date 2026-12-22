@IsTest
private class ReplyNotificationTest {

    static Account candidate(String name, String email) {
        Account a = new Account(Name = name, Personal_Email__c = email,
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId());
        insert a;
        return a;
    }

    static Candidate_Communication__c root(Account a, String ref) {
        Candidate_Communication__c c = new Candidate_Communication__c(Candidate_Account__c = a.Id, Channel__c = 'Email',
            Direction__c = 'Outbound', Source__c = 'Recruiter Console', Recipient__c = a.Personal_Email__c,
            Subject__c = 'Exciting Opportunity [' + ref + ']', Message_Body__c = 'Hello',
            Sent_Date__c = Datetime.now(), Delivery_Status__c = 'Sent', Conversation_Ref__c = ref,
            Conversation_Status__c = 'Waiting for Candidate', Responsible_Recruiter__c = UserInfo.getUserId());
        insert c;
        return c;
    }

    static Messaging.InboundEmailResult reply(String fromAddr, String subject, String body) {
        Messaging.InboundEmail e = new Messaging.InboundEmail();
        e.fromAddress = fromAddr;
        e.subject = subject;
        e.plainTextBody = body;
        e.messageId = '<' + Crypto.getRandomInteger() + '@example.com>';
        return new ConnectInboundEmailHandler().handleInboundEmail(e, new Messaging.InboundEnvelope());
    }

    static final String QUOTED = 'Yes, I am interested\n\nOn Thu, Dec 17, 2026 at 4:23 PM Recruiter <recruiter@example.com> wrote:\n> Old email text';

    @IsTest
    static void verifiedReplyHasPlainTitleAndNoQuotedText() {
        Account a = candidate('Notify Candidate', 'notify@example.com');
        root(a, 'QB-800001');
        Messaging.InboundEmailResult res = reply('notify@example.com', 'Re: Exciting Opportunity [QB-800001]', QUOTED);
        System.assertEquals(true, res.success, 'handler message: ' + res.message);
        System.assertEquals(1, ConnectNotificationService.customNotificationsSent);
        System.assertEquals(1, ConnectNotificationService.internalEmailsSent);
        System.assertEquals('New reply from Notify Candidate', ConnectNotificationService.lastTitle);
        System.assertEquals('Yes, I am interested', ConnectNotificationService.lastBody);
    }

    @IsTest
    static void unverifiedReplyNotifiesTheRecruiter() {
        Account a = candidate('Unverified Notify', 'real@example.com');
        root(a, 'QB-800002');
        Messaging.InboundEmailResult res = reply('someone.else@example.com', 'Re: Exciting Opportunity [QB-800002]', QUOTED);
        System.assertEquals(false, res.success);
        System.assertEquals(1, ConnectNotificationService.customNotificationsSent);
        System.assert(ConnectNotificationService.lastTitle.startsWith('Unverified reply for Unverified Notify'), ConnectNotificationService.lastTitle);
        System.assert(ConnectNotificationService.lastBody.contains('someone.else@example.com'), ConnectNotificationService.lastBody);
        System.assert(!ConnectNotificationService.lastBody.contains('wrote:'), ConnectNotificationService.lastBody);
    }

    @IsTest
    static void replyWithoutConversationNotifiesTheOwner() {
        candidate('Direct Notify', 'directnotify@example.com');
        Messaging.InboundEmailResult res = reply('directnotify@example.com', 'My availability', 'Free from Monday.');
        System.assertEquals(true, res.success, 'handler message: ' + res.message);
        System.assertEquals(1, ConnectNotificationService.customNotificationsSent);
        System.assertEquals('New reply from Direct Notify', ConnectNotificationService.lastTitle);
    }

    @IsTest
    static void emailAlertCanBeSwitchedOff() {
        ConnectNotificationService.testEmailAlertsDisabled = true;
        Account a = candidate('Quiet Candidate', 'quiet@example.com');
        root(a, 'QB-800003');
        Messaging.InboundEmailResult res = reply('quiet@example.com', 'Re: Exciting Opportunity [QB-800003]', 'Thanks');
        System.assertEquals(true, res.success, 'handler message: ' + res.message);
        System.assertEquals(1, ConnectNotificationService.customNotificationsSent);
        System.assertEquals(0, ConnectNotificationService.internalEmailsSent);
    }

    @IsTest
    static void cleanPreviewHandlesBlankText() {
        System.assertEquals(null, ConnectNotificationService.cleanPreview(null));
        System.assertEquals('a b', ConnectNotificationService.cleanPreview('a\n  b'));
    }
}