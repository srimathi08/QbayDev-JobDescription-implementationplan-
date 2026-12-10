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
        // a Lead has no Chatter posts here, only the follow
        Lead l = new Lead(LastName = 'Feedless', Company = 'Acme');
        insert l;
        Assert.isFalse(CmChatterController.getFeed(l.Id).canPost);
        // a comment on a post that does not exist is logged and reported
        try {
            CmChatterController.addComment('0D5000000000000AAA', 'hello');
            Assert.fail('expected an error');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().startsWith('Could not add the comment'), e.getMessage());
        }
    }
}
