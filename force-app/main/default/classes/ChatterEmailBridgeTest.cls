@IsTest
private class ChatterEmailBridgeTest {

    @IsTest
    static void testOutboundOpportunityAndAccountChatterPostsAndInboundReply() {
        // 18-12-2026: outbound emailing now needs Connect Setting "Chatter Email Bridge" switched on
        ChatterEmailBridge.testBridgeEnabled = true;
        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Id clientRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Direct_Customers').getRecordTypeId();

        Account candAcc = new Account(
            Name = 'Priya Chatter Test',
            Type = 'Candidate',
            RecordTypeId = candRt,
            Personal_Email__c = 'priya.chatter@example.com'
        );
        Account clientAcc = new Account(Name = 'Acme Client Chatter', RecordTypeId = clientRt);
        insert new List<Account>{ candAcc, clientAcc };

        Opportunity opp = new Opportunity(
            Name = 'Senior Apex Engineer',
            AccountId = clientAcc.Id,
            StageName = 'Internal Eval',
            CloseDate = Date.today().addDays(15)
        );
        insert opp;

        Test.startTest();
        // 1. Non-candidate email in Chatter post should not send
        FeedItem nonCandPost = new FeedItem(ParentId = opp.Id, Body = 'Internal note cc manager@othercompany.com');
        insert nonCandPost;
        System.assertEquals(0, ChatterEmailBridge.emailsSentInTest);

        // 2. Recruiter posts on Opportunity mentioning candidate email
        FeedItem oppPost = new FeedItem(
            ParentId = opp.Id,
            Body = '<p>Hi priya.chatter@example.com, are you available for an interview tomorrow?</p>'
        );
        insert oppPost;
        System.assertEquals(1, ChatterEmailBridge.emailsSentInTest);
        List<FeedComment> oppComments = [SELECT CommentBody FROM FeedComment WHERE FeedItemId = :oppPost.Id];
        System.assertEquals(1, oppComments.size());
        System.assert(oppComments[0].CommentBody.contains('priya.chatter@example.com'));

        // 3. Recruiter posts on Candidate Account mentioning candidate email
        FeedItem accPost = new FeedItem(
            ParentId = candAcc.Id,
            Body = 'Sending JD to priya.chatter@example.com for review.'
        );
        insert accPost;
        System.assertEquals(2, ChatterEmailBridge.emailsSentInTest);

        // 4. Candidate replies by email -> routed to FeedComment on oppPost without creating Service__c
        Messaging.InboundEmail replyEmail = new Messaging.InboundEmail();
        replyEmail.fromAddress = 'priya.chatter@example.com';
        replyEmail.fromName = 'Priya';
        replyEmail.subject = 'Re: Senior Apex Engineer [Ref:' + oppPost.Id + ']';
        replyEmail.plainTextBody = 'Yes, I am available at 3 PM IST.\n\nOn Thu, Dec 17, 2026 wrote:\n> Hi priya.chatter@example.com...';
        Messaging.InboundEmail.BinaryAttachment att = new Messaging.InboundEmail.BinaryAttachment();
        att.fileName = 'Availability.txt';
        att.body = Blob.valueOf('3 PM IST');
        replyEmail.binaryAttachments = new List<Messaging.InboundEmail.BinaryAttachment>{ att };

        Messaging.InboundEnvelope env = new Messaging.InboundEnvelope();
        env.fromAddress = 'priya.chatter@example.com';
        Messaging.InboundEmailResult res = new parseEmail().handleInboundEmail(replyEmail, env);
        Test.stopTest();

        System.assertEquals(true, res.success);
        List<FeedComment> allComments = [SELECT CommentBody FROM FeedComment WHERE FeedItemId = :oppPost.Id ORDER BY CreatedDate ASC];
        System.assertEquals(2, allComments.size());
        System.assert(allComments[1].CommentBody.contains('Yes, I am available at 3 PM IST.'));
        System.assert(!allComments[1].CommentBody.contains('On Thu, Dec 17'), 'Quoted history must be stripped');
        System.assertEquals(0, [SELECT COUNT() FROM Service__c], 'Email reply must not create a resume/JD Service__c');
    }
}