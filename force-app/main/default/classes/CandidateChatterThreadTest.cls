@IsTest
private class CandidateChatterThreadTest {

    static Account candidate() {
        Account a = new Account(Name = 'Thread Candidate', Personal_Email__c = 'thread.cand@example.com',
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId());
        insert a;
        return a;
    }

    static Candidate_Communication__c root(Id accountId) {
        Candidate_Communication__c r = new Candidate_Communication__c(Candidate_Account__c = accountId, Direction__c = 'Outbound',
            Source__c = 'Recruiter Console', Channel__c = 'Email', Recipient__c = 'thread.cand@example.com',
            Subject__c = 'Opportunity [QB-9001]', Message_Body__c = 'Hello', Conversation_Ref__c = 'QB-9001',
            Sent_Date__c = Datetime.now(), Delivery_Status__c = 'Sent', Conversation_Status__c = 'Waiting for Candidate');
        insert r;
        return r;
    }

    static Candidate_Communication__c inboundReply(Id accountId, Id rootId) {
        Candidate_Communication__c c = new Candidate_Communication__c(Candidate_Account__c = accountId, Parent_Communication__c = rootId,
            Direction__c = 'Inbound', Source__c = 'Candidate Reply Portal', Channel__c = 'Email', Recipient__c = 'thread.cand@example.com',
            Subject__c = 'Re: Opportunity [QB-9001]', Message_Body__c = 'I am interested.', Conversation_Ref__c = 'QB-9001',
            Sent_Date__c = Datetime.now(), Delivery_Status__c = 'Delivered');
        insert c;
        return c;
    }

    @IsTest
    static void startPostsAndLinksThenCommentsGoUnderIt() {
        Account a = candidate();
        Candidate_Communication__c r = root(a.Id);
        Id postId = CandidateChatterThread.start(a.Id, r.Id, 'thread.cand@example.com', 'Opportunity [QB-9001]', 'Hello there');
        System.assertNotEquals(null, postId);
        FeedItem fi = [SELECT Body, Visibility FROM FeedItem WHERE Id = :postId];
        System.assert(fi.Body.startsWith('[Email sent] To: thread.cand@example.com | Subject: Opportunity [QB-9001]'), fi.Body);
        System.assertEquals('InternalUsers', fi.Visibility);
        System.assertEquals(postId, [SELECT Chatter_Thread_Id__c FROM Candidate_Communication__c WHERE Id = :r.Id].Chatter_Thread_Id__c);
        System.assertEquals(true, CandidateChatterThread.comment(r.Id, '[Email sent] Subject: follow-up'));
        System.assertEquals(1, [SELECT COUNT() FROM FeedComment WHERE FeedItemId = :postId]);
        System.assertEquals(0, ChatterEmailBridge.emailsSentInTest, 'thread posts are never emailed to the candidate');
    }

    @IsTest
    static void deletedOrMissingThreadFallsBack() {
        Account a = candidate();
        Candidate_Communication__c r = root(a.Id);
        System.assertEquals(false, CandidateChatterThread.comment(r.Id, 'x'), 'no thread yet');
        Id postId = CandidateChatterThread.start(a.Id, r.Id, 'thread.cand@example.com', 's', 'b');
        delete new FeedItem(Id = postId);
        System.assertEquals(false, CandidateChatterThread.comment(r.Id, 'x'), 'deleted thread');
        CandidateChatterThread.link(r.Id, 'not-an-id');
        System.assert(CandidateChatterThread.threadsFor(new Set<Id>{ r.Id }).isEmpty());
        System.assertEquals(null, CandidateChatterThread.start(null, r.Id, 'x', 'y', 'z'));
    }

    @IsTest
    static void replyBecomesACommentInTheThread() {
        Account a = candidate();
        Candidate_Communication__c r = root(a.Id);
        Id postId = CandidateChatterThread.start(a.Id, r.Id, 'thread.cand@example.com', 'Opportunity [QB-9001]', 'Hello');
        Candidate_Communication__c c = inboundReply(a.Id, r.Id);
        Test.startTest();
        EventBus.publish(new Candidate_Reply_Post__e(Communication_Id__c = c.Id,
            Body__c = '[Candidate reply] Subject: Re: Opportunity [QB-9001]\nMessage: I am interested.\n\nOn Thu, Dec 17, 2026 at 4:23 PM Recruiter <r@x.com> wrote:\n> Hello'));
        Test.getEventBus().deliver();
        Test.stopTest();
        List<FeedComment> comments = [SELECT CommentBody FROM FeedComment WHERE FeedItemId = :postId];
        System.assertEquals(1, comments.size(), comments);
        System.assertEquals('[Candidate reply] I am interested.', comments[0].CommentBody);
        System.assertEquals(1, [SELECT COUNT() FROM FeedItem WHERE ParentId = :a.Id AND Type = 'TextPost'], 'no separate post');
        System.assertEquals(true, [SELECT Chatter_Published__c FROM Candidate_Communication__c WHERE Id = :c.Id].Chatter_Published__c);
    }

    @IsTest
    static void replyWithoutThreadIsStillAPost() {
        Account a = candidate();
        Candidate_Communication__c r = root(a.Id);
        Candidate_Communication__c c = inboundReply(a.Id, r.Id);
        Test.startTest();
        EventBus.publish(new Candidate_Reply_Post__e(Communication_Id__c = c.Id, Body__c = '[Candidate reply] Subject: s\nMessage: hi'));
        Test.getEventBus().deliver();
        Test.stopTest();
        System.assertEquals(1, [SELECT COUNT() FROM FeedItem WHERE ParentId = :a.Id AND Type = 'TextPost']);
    }

    @IsTest
    static void flowSenderLinksOrStartsThread() {
        Account a = candidate();
        FeedItem flowPost = new FeedItem(ParentId = a.Id, Body = '[Shortlisted] Presented for Java', Type = 'TextPost');
        insert flowPost;
        CandidateFlowEmailSender.testReplyAddressOverride = 'replies@example.com';
        CandidateFlowEmailSender.Request withPost = new CandidateFlowEmailSender.Request();
        withPost.accountId = a.Id; withPost.recipientEmail = 'thread.cand@example.com'; withPost.subject = 'Shortlisted';
        withPost.htmlBody = '<p>Good news</p>'; withPost.chatterThreadId = flowPost.Id;
        CandidateFlowEmailSender.Request noPost = new CandidateFlowEmailSender.Request();
        noPost.accountId = a.Id; noPost.recipientEmail = 'thread.cand@example.com'; noPost.subject = 'Update';
        noPost.htmlBody = '<p>Update</p>';
        CandidateFlowEmailSender.send(new List<CandidateFlowEmailSender.Request>{ withPost, noPost });
        Map<String, String> threadBySubject = new Map<String, String>();
        for (Candidate_Communication__c r : [SELECT Subject__c, Chatter_Thread_Id__c FROM Candidate_Communication__c WHERE Candidate_Account__c = :a.Id]) {
            threadBySubject.put(r.Subject__c.substringBefore(' ['), r.Chatter_Thread_Id__c);
        }
        System.assertEquals(String.valueOf(flowPost.Id), threadBySubject.get('Shortlisted'));
        System.assertNotEquals(null, threadBySubject.get('Update'));
        System.assert([SELECT Body FROM FeedItem WHERE Id = :threadBySubject.get('Update')].Body.startsWith('[Email sent] To: thread.cand@example.com'));
    }

    @IsTest
    static void helpers() {
        System.assertEquals('[Candidate reply] hi', CandidateChatterThread.asComment('[Candidate reply] Subject: s\nMessage: hi'));
        System.assertEquals('plain', CandidateChatterThread.asComment('plain'));
        System.assertEquals(null, CandidateChatterThread.asComment(null));
        System.assertEquals('', CandidateChatterThread.preview(null));
        System.assert(CandidateChatterThread.preview('x'.repeat(700)).endsWith(' ...'));
        CandidateChatterThread.linkAll(null);
    }
}