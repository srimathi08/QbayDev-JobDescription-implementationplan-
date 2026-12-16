/**
 * Candidate Matching - Chatter in the record drawer (Part 1, 10-12-2026).
 * Posts of a record with their comments and likes, and the running user's follow, like the standard Chatter feed:
 * comment on a post, like / unlike, follow / unfollow the record. New posts still go through
 * CmWorkspaceController.postFeed (MatchCenterController.postToFeed, with @mention).
 * Runs with sharing; Chatter's own rules decide who may see, comment and like. Errors are logged to Error_Log.
 */
public with sharing class CmChatterController {
    // CM-R4 (14-12-2026): Lead added - Chatter feed tracking is on for Lead in QbayDev
    static final Set<String> FEED_OBJECTS = new Set<String>{ 'Account', 'Opportunity', 'Lead' };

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
        @AuraEnabled public List<FileRef> files = new List<FileRef>();
        @AuraEnabled public Poll poll;
    }
    /** Part 1b: a file attached to a post (opens in the standard file preview) */
    public class FileRef {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String title;
        @AuraEnabled public String ext;
    }
    /** Part 1b: a Chatter poll with its choices, vote counts and the running user's vote */
    public class Poll {
        @AuraEnabled public Integer totalVotes = 0;
        @AuraEnabled public String myChoiceId;
        @AuraEnabled public List<PollChoice> choices = new List<PollChoice>();
    }
    public class PollChoice {
        @AuraEnabled public String id;
        @AuraEnabled public String text;
        @AuraEnabled public Integer votes = 0;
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
            Set<Id> versionIds = new Set<Id>();
            Map<Id, List<FeedAttachment>> postAtt = new Map<Id, List<FeedAttachment>>();
            Map<Id, Post> byId = new Map<Id, Post>();
            for (FeedItem fi : [
                SELECT Id, Body, Title, Type, CreatedDate, CreatedBy.Name, LikeCount,
                    (SELECT Id, RecordId, Title, Type FROM FeedAttachments),
                    (SELECT Id, CommentBody, CreatedDate, CreatedBy.Name FROM FeedComments ORDER BY CreatedDate LIMIT 20),
                    (SELECT Id, CreatedById FROM FeedLikes)
                FROM FeedItem WHERE ParentId = :recordId ORDER BY CreatedDate DESC LIMIT 20
            ]) {
                String body = fi.Body == null ? fi.Title : fi.Body.stripHtmlTags();
                if (String.isBlank(body) && fi.FeedAttachments.isEmpty() && fi.Type != 'PollPost') continue;
                if (body == null) body = '';
                Post p = new Post();
                p.id = fi.Id;
                p.author = fi.CreatedBy?.Name;
                p.body = body.abbreviate(2000);
                p.whenOn = fi.CreatedDate;
                p.likeCount = fi.LikeCount == null ? 0 : fi.LikeCount;
                for (FeedLike l : fi.FeedLikes) if (l.CreatedById == me) p.likedByMe = true;
                for (FeedAttachment a : fi.FeedAttachments) if (a.Type == 'Content' && a.RecordId != null) versionIds.add(a.RecordId);
                if (fi.Type == 'PollPost') p.poll = readPoll(fi.Id);
                postAtt.put(fi.Id, fi.FeedAttachments);
                for (FeedComment c : fi.FeedComments) {
                    Comment x = new Comment();
                    x.id = c.Id;
                    x.author = c.CreatedBy?.Name;
                    x.body = c.CommentBody == null ? '' : c.CommentBody.stripHtmlTags().abbreviate(1000);
                    x.whenOn = c.CreatedDate;
                    p.comments.add(x);
                }
                f.posts.add(p);
                byId.put(p.id, p);
            }
            if (!versionIds.isEmpty()) {
                Map<Id, ContentVersion> versions = new Map<Id, ContentVersion>(
                    [SELECT Id, ContentDocumentId, Title, FileExtension FROM ContentVersion WHERE Id IN :versionIds]
                );
                for (Id postId : postAtt.keySet()) {
                    for (FeedAttachment a : postAtt.get(postId)) {
                        ContentVersion v = versions.get(a.RecordId);
                        if (v == null) continue;
                        FileRef r = new FileRef();
                        r.documentId = v.ContentDocumentId;
                        r.title = v.Title;
                        r.ext = v.FileExtension;
                        byId.get(postId).files.add(r);
                    }
                }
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
            throw aura(CmErrors.friendly('Could not add the comment', e));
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
            throw aura(CmErrors.friendly('Could not change the like', e));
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
            throw aura(CmErrors.friendly('Could not change the follow', e));
        }
    }


    /**
     * Part 1b: a post with files. The files were already uploaded to the record (lightning-file-upload);
     * they are attached to one new post with the text, like "Share" with attachments in the standard feed.
     */
    @AuraEnabled
    public static Id postWithFiles(Id recordId, String text, List<Id> documentIds) {
        if (recordId == null || documentIds == null || documentIds.isEmpty()) throw aura('Attach a file first.');
        try {
            List<ContentVersion> versions = [
                SELECT Id FROM ContentVersion WHERE ContentDocumentId IN :documentIds AND IsLatest = TRUE
            ];
            if (versions.isEmpty()) throw aura('The files were not found.');
            FeedItem fi = new FeedItem(ParentId = recordId, Body = String.isBlank(text) ? null : text.trim().left(10000));
            insert fi;
            List<FeedAttachment> att = new List<FeedAttachment>();
            for (ContentVersion v : versions) att.add(new FeedAttachment(FeedEntityId = fi.Id, RecordId = v.Id, Type = 'Content'));
            insert att;
            return fi.Id;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmChatterController', 'postWithFiles');
            throw aura(CmErrors.friendly('Could not post the files', e));
        }
    }

    /** Part 1b: a poll (question + 2 to 10 choices), through Connect API like the standard Poll publisher action. */
    @AuraEnabled
    public static String postPoll(Id recordId, String question, List<String> choices) {
        List<String> clean = new List<String>();
        for (String c : choices == null ? new List<String>() : choices) if (String.isNotBlank(c)) clean.add(c.trim().left(100));
        if (recordId == null || String.isBlank(question) || clean.size() < 2 || clean.size() > 10) {
            throw aura('Write a question and 2 to 10 choices.');
        }
        try {
            ConnectApi.FeedItemInput input = new ConnectApi.FeedItemInput();
            input.subjectId = recordId;
            ConnectApi.MessageBodyInput body = new ConnectApi.MessageBodyInput();
            body.messageSegments = new List<ConnectApi.MessageSegmentInput>();
            ConnectApi.TextSegmentInput t = new ConnectApi.TextSegmentInput();
            t.text = question.trim().left(10000);
            body.messageSegments.add(t);
            input.body = body;
            ConnectApi.PollCapabilityInput poll = new ConnectApi.PollCapabilityInput();
            poll.choices = clean;
            input.capabilities = new ConnectApi.FeedElementCapabilitiesInput();
            input.capabilities.poll = poll;
            return ConnectApi.ChatterFeeds.postFeedElement(Network.getNetworkId(), input).id;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmChatterController', 'postPoll');
            throw aura(CmErrors.friendly('Could not post the poll', e));
        }
    }

    /** Part 1b: vote on a poll (voting again changes the vote). */
    @AuraEnabled
    public static void votePoll(Id feedItemId, String choiceId) {
        if (feedItemId == null || String.isBlank(choiceId)) throw aura('Pick a choice.');
        try {
            ConnectApi.ChatterFeeds.voteOnFeedElementPoll(Network.getNetworkId(), feedItemId, choiceId);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmChatterController', 'votePoll');
            throw aura(CmErrors.friendly('Could not save the vote', e));
        }
    }

    static Poll readPoll(Id feedItemId) {
        try {
            ConnectApi.PollCapability c = ConnectApi.ChatterFeeds.getFeedElementPoll(Network.getNetworkId(), feedItemId);
            Poll p = new Poll();
            p.totalVotes = c.totalVoteCount == null ? 0 : c.totalVoteCount;
            p.myChoiceId = c.myChoiceId;
            for (ConnectApi.FeedPollChoice ch : c.choices) {
                PollChoice x = new PollChoice();
                x.id = ch.id;
                x.text = ch.text;
                x.votes = ch.voteCount == null ? 0 : ch.voteCount;
                p.choices.add(x);
            }
            return p;
        } catch (Exception e) {
            return null; // the post still shows; the poll part is left out
        }
    }

    static AuraHandledException aura(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}