@IsTest
private class CmChatterControllerTest {

    static Account client() {
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Direct_Customers').getRecordTypeId();
        Account a = new Account(Name = 'Chatter Client', RecordTypeId = rt);
        insert a;
        return a;
    }

    @IsTest
    static void commentsLikesAndFollow() {
        Account a = client();
        FeedItem post = new FeedItem(ParentId = a.Id, Body = 'Client asked for two more profiles.', Type = 'TextPost');
        insert post;

        Test.startTest();
        CmChatterController.addComment(post.Id, 'Sending them today.');
        Assert.isTrue(CmChatterController.toggleLike(post.Id), 'first click likes');
        CmChatterController.Feed f = CmChatterController.getFeed(a.Id);
        Assert.isTrue(f.canPost);
        Assert.areEqual(1, f.posts.size());
        Assert.areEqual(1, f.posts[0].comments.size());
        Assert.areEqual('Sending them today.', f.posts[0].comments[0].body);
        Assert.isTrue(f.posts[0].likedByMe);
        Assert.areEqual(1, f.posts[0].likeCount);
        Assert.isFalse(CmChatterController.toggleLike(post.Id), 'second click takes the like back');

        Boolean following = CmChatterController.getFeed(a.Id).following;
        Assert.areEqual(!following, CmChatterController.toggleFollow(a.Id));
        Assert.areEqual(following, CmChatterController.toggleFollow(a.Id));
        Test.stopTest();
    }

    @IsTest
    static void checksItsInput() {
        for (Integer i = 0; i < 4; i++) {
            try {
                if (i == 0) CmChatterController.getFeed(null);
                if (i == 1) CmChatterController.addComment(null, 'x');
                if (i == 2) CmChatterController.toggleLike(null);
                if (i == 3) CmChatterController.toggleFollow(null);
                Assert.fail('expected an error for case ' + i);
            } catch (AuraHandledException e) {
                Assert.isFalse(String.isBlank(e.getMessage()));
            }
        }
        // CM-R4: Chatter is on for Lead, so a lead gets its feed and can take posts
        Lead l = new Lead(LastName = 'Feedful', Company = 'Acme');
        insert l;
        insert new FeedItem(ParentId = l.Id, Body = 'Called, interested', Type = 'TextPost');
        CmChatterController.Feed lf = CmChatterController.getFeed(l.Id);
        Assert.isTrue(lf.canPost);
        Assert.areEqual(1, lf.posts.size());
        // a Contact has no Chatter posts here, only the follow
        Contact c = new Contact(LastName = 'Feedless');
        insert c;
        Assert.isFalse(CmChatterController.getFeed(c.Id).canPost);
        // a comment on a post that does not exist is logged and reported
        try {
            CmChatterController.addComment('0D5000000000000AAA', 'hello');
            Assert.fail('expected an error');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().startsWith('Could not add the comment'), e.getMessage());
        }
    }

    @IsTest
    static void postsWithFiles() {
        Account a = client();
        ContentVersion v = new ContentVersion(Title = 'Client brief', PathOnClient = 'brief.txt', VersionData = Blob.valueOf('two Java profiles'), FirstPublishLocationId = a.Id);
        insert v;
        Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :v.Id].ContentDocumentId;

        Test.startTest();
        Id postId = CmChatterController.postWithFiles(a.Id, 'Brief attached.', new List<Id>{ docId });
        CmChatterController.Feed f = CmChatterController.getFeed(a.Id);
        Test.stopTest();

        Assert.isNotNull(postId);
        CmChatterController.Post p;
        for (CmChatterController.Post x : f.posts) if (x.id == postId) p = x;
        Assert.isNotNull(p, 'the new post is in the feed');
        Assert.areEqual(1, p.files.size());
        Assert.areEqual(docId, p.files[0].documentId);
        Assert.areEqual('Client brief', p.files[0].title);
        try {
            CmChatterController.postWithFiles(a.Id, 'x', new List<Id>());
            Assert.fail('expected an error');
        } catch (AuraHandledException e) {
            Assert.isFalse(String.isBlank(e.getMessage()));
        }
    }

    @IsTest
    static void pollNeedsQuestionAndChoices() {
        Account a = client();
        for (List<String> choices : new List<List<String>>{ null, new List<String>{ 'Only one' }, new List<String>{ 'A', ' ' } }) {
            try {
                CmChatterController.postPoll(a.Id, 'Which slot?', choices);
                Assert.fail('expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('2 to 10 choices'), e.getMessage());
            }
        }
        try {
            CmChatterController.votePoll(null, null);
            Assert.fail('expected an error');
        } catch (AuraHandledException e) {
            Assert.isFalse(String.isBlank(e.getMessage()));
        }
    }

    /** Connect API (polls) needs org data in tests. */
    @IsTest(SeeAllData=true)
    static void pollPostAndVote() {
        Account a = client();
        Test.startTest();
        String postId = CmChatterController.postPoll(a.Id, 'Which interview slot suits the client?', new List<String>{ 'Monday', 'Tuesday' });
        CmChatterController.Feed f = CmChatterController.getFeed(a.Id);
        CmChatterController.Post p;
        for (CmChatterController.Post x : f.posts) if (x.id == postId) p = x;
        Assert.isNotNull(p, 'the poll is in the feed');
        Assert.isNotNull(p.poll, 'the poll choices are read');
        Assert.areEqual(2, p.poll.choices.size());
        CmChatterController.votePoll(postId, p.poll.choices[1].id);
        Test.stopTest();
        CmChatterController.Post again;
        for (CmChatterController.Post x : CmChatterController.getFeed(a.Id).posts) if (x.id == postId) again = x;
        Assert.areEqual(p.poll.choices[1].id, again.poll.myChoiceId);
        Assert.areEqual(1, again.poll.totalVotes);
    }
}
