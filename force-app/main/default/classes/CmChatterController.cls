/**
 * Candidate Matching - Chatter in the record drawer (Part 1, 10-12-2026).
 * Posts of a record with their comments and likes, and the running user's follow, like the standard Chatter feed:
 * comment on a post, like / unlike, follow / unfollow the record. New posts still go through
 * CmWorkspaceController.postFeed (MatchCenterController.postToFeed, with @mention).
 * Runs with sharing; Chatter's own rules decide who may see, comment and like. Errors are logged to Error_Log.
 */
public with sharing class CmChatterController {
    static final Set<String> FEED_OBJECTS = new Set<String>{ 'Account', 'Opportunity' };

    public class Comment {
        @AuraEnabled public Id id;
        @AuraEnabled public String author;
        @AuraEnabled public String body;
        @AuraEnabled public Datetime whenOn;
    }
    public class Post {
        @AuraEnabled public Id id;
        @AuraEnabled public String author;
        @AuraEnabled public String body;
        @AuraEnabled public Datetime whenOn;
        @AuraEnabled public Integer likeCount = 0;
        @AuraEnabled public Boolean likedByMe = false;
        @AuraEnabled public List<Comment> comments = new List<Comment>();
    }
    public class Feed {
        @AuraEnabled public Boolean canPost = false;
        @AuraEnabled public Boolean following = false;
        @AuraEnabled public List<Post> posts = new List<Post>();
    }

    @AuraEnabled
    public static Feed getFeed(Id recordId) {
        if (recordId == null) throw aura('No record.');
        Feed f = new Feed();
        try {
            f.following = [SELECT COUNT() FROM EntitySubscription WHERE ParentId = :recordId AND SubscriberId = :UserInfo.getUserId() LIMIT 1] > 0;
        } catch (Exception e) {
            f.following = false; // object without feed tracking
        }
        if (!FEED_OBJECTS.contains(String.valueOf(recordId.getSObjectType()))) return f;
        try {
            Id me = UserInfo.getUserId();
            for (FeedItem fi : [
                SELECT Id, Body, Title, CreatedDate, CreatedBy.Name, LikeCount,
                    (SELECT Id, CommentBody, CreatedDate, CreatedBy.Name FROM FeedComments ORDER BY CreatedDate LIMIT 20),
                    (SELECT Id, CreatedById FROM FeedLikes)
                FROM FeedItem WHERE ParentId = :recordId ORDER BY CreatedDate DESC LIMIT 20
            ]) {
                String body = fi.Body == null ? fi.Title : fi.Body.stripHtmlTags();
                if (String.isBlank(body)) continue;
                Post p = new Post();
                p.id = fi.Id;
                p.author = fi.CreatedBy?.Name;
                p.body = body.abbreviate(2000);
                p.whenOn = fi.CreatedDate;
                p.likeCount = fi.LikeCount == null ? 0 : fi.LikeCount;
                for (FeedLike l : fi.FeedLikes) if (l.CreatedById == me) p.likedByMe = true;
                for (FeedComment c : fi.FeedComments) {
                    Comment x = new Comment();
                    x.id = c.Id;
                    x.author = c.CreatedBy?.Name;
                    x.body = c.CommentBody == null ? '' : c.CommentBody.stripHtmlTags().abbreviate(1000);
                    x.whenOn = c.CreatedDate;
                    p.comments.add(x);
                }
                f.posts.add(p);
            }
            f.canPost = true;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmChatterController', 'getFeed');
            f.canPost = false; // Chatter is off for this object
        }
        return f;
    }

    @AuraEnabled
    public static void addComment(Id feedItemId, String text) {
        if (feedItemId == null || String.isBlank(text)) throw aura('Write a comment first.');
        try {
            insert new FeedComment(FeedItemId = feedItemId, CommentBody = text.trim().left(10000));
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmChatterController', 'addComment');
            throw aura('Could not add the comment: ' + e.getMessage());
        }
    }

    /** Likes the post, or takes the like back when the user already liked it. Returns true when it is now liked. */
    @AuraEnabled
    public static Boolean toggleLike(Id feedItemId) {
        if (feedItemId == null) throw aura('No post.');
        try {
            Id me = UserInfo.getUserId();
            List<FeedLike> mine = new List<FeedLike>();
            for (FeedItem fi : [SELECT Id, (SELECT Id, CreatedById FROM FeedLikes) FROM FeedItem WHERE Id = :feedItemId LIMIT 1]) {
                for (FeedLike l : fi.FeedLikes) if (l.CreatedById == me) mine.add(l);
            }
            if (!mine.isEmpty()) {
                delete mine;
                return false;
            }
            insert new FeedLike(FeedItemId = feedItemId);
            return true;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmChatterController', 'toggleLike');
            throw aura('Could not change the like: ' + e.getMessage());
        }
    }

    /** Follows the record, or stops following it. Returns true when the user now follows it. */
    @AuraEnabled
    public static Boolean toggleFollow(Id recordId) {
        if (recordId == null) throw aura('No record.');
        try {
            Id me = UserInfo.getUserId();
            List<EntitySubscription> subs = [
                SELECT Id FROM EntitySubscription WHERE ParentId = :recordId AND SubscriberId = :me LIMIT 1
            ];
            if (!subs.isEmpty()) {
                delete subs;
                return false;
            }
            insert new EntitySubscription(ParentId = recordId, SubscriberId = me);
            return true;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmChatterController', 'toggleFollow');
            throw aura('Could not change the follow: ' + e.getMessage());
        }
    }

    static AuraHandledException aura(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}
