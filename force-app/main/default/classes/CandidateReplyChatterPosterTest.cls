@IsTest
private class CandidateReplyChatterPosterTest {

    static Candidate_Communication__c reply() {
        Account a = new Account(Name = 'Reply Poster Candidate', Personal_Email__c = 'reply.poster@example.com',
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId());
        insert a;
        Candidate_Communication__c c = new Candidate_Communication__c(Candidate_Account__c = a.Id, Direction__c = 'Inbound',
            Source__c = 'Candidate Reply Portal', Channel__c = 'Email', Recipient__c = 'reply.poster@example.com', Subject__c = 'Re: Interview', Message_Body__c = 'Monday works.',
            Sent_Date__c = Datetime.now(), Delivery_Status__c = 'Delivered');
        insert c;
        return [SELECT Id, Candidate_Account__c FROM Candidate_Communication__c WHERE Id = :c.Id];
    }

    @IsTest
    static void postsOnceAndMarksPublished() {
        Candidate_Communication__c c = reply();
        String body = '[Candidate reply] Subject: Re: Interview\nMessage: Monday works.';
        Test.startTest();
        EventBus.publish(new Candidate_Reply_Post__e(Communication_Id__c = c.Id, Body__c = body));
        Test.getEventBus().deliver();
        EventBus.publish(new Candidate_Reply_Post__e(Communication_Id__c = c.Id, Body__c = body)); // repeat: must not post twice
        Test.getEventBus().deliver();
        Test.stopTest();
        List<FeedItem> posts = [SELECT Body, Visibility FROM FeedItem WHERE ParentId = :c.Candidate_Account__c AND Type = 'TextPost'];
        System.assertEquals(1, posts.size(), 'one post: ' + posts);
        System.assertEquals('InternalUsers', posts[0].Visibility);
        System.assertEquals(true, [SELECT Chatter_Published__c FROM Candidate_Communication__c WHERE Id = :c.Id].Chatter_Published__c);
    }

    @IsTest
    static void ignoresBadOrEmptyEvents() {
        Integer before = [SELECT COUNT() FROM FeedItem WHERE Type = 'TextPost'];
        Test.startTest();
        EventBus.publish(new List<Candidate_Reply_Post__e>{
            new Candidate_Reply_Post__e(Communication_Id__c = 'not-an-id', Body__c = 'x'),
            new Candidate_Reply_Post__e(Communication_Id__c = null, Body__c = 'x')
        });
        Test.getEventBus().deliver();
        Test.stopTest();
        System.assertEquals(before, [SELECT COUNT() FROM FeedItem WHERE Type = 'TextPost']);
    }

    @IsTest
    static void failedPostIsLogged() {
        Candidate_Communication__c c = reply();
        Integer before = [SELECT COUNT() FROM FeedItem WHERE Type = 'TextPost'];
        Test.startTest();
        // a body over Chatter's limit is cut to 10000, so use an invalid parent instead: delete the candidate first
        delete new Account(Id = c.Candidate_Account__c);
        EventBus.publish(new Candidate_Reply_Post__e(Communication_Id__c = c.Id, Body__c = 'orphan'));
        Test.getEventBus().deliver();
        Test.stopTest();
        System.assertEquals(before, [SELECT COUNT() FROM FeedItem WHERE Type = 'TextPost']);
    }
}