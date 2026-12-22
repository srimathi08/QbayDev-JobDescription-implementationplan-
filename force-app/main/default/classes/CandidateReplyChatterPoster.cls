/**
 * Posts a candidate reply (reply link or email) to the candidate's internal Chatter (17-12-2026).
 * Called from the Candidate_Reply_Post__e platform event, so it runs as the Automated Process user.
 * Replies saved by an external portal user cannot post internal-only Chatter themselves; this can.
 * The post text is built by the Candidate_Communication_Incoming_Chatter Flow.
 */
public without sharing class CandidateReplyChatterPoster {

    public class PostException extends Exception {}

    /**
     * Removes the quoted earlier email that mail apps add under a reply (17-12-2026), e.g.
     * "On Thu, ... <x@y.com> wrote:", lines starting with ">", "-----Original Message-----" or an Outlook
     * "From: ... Sent: ..." block. The first line (the post header) is never cut. The full email stays on
     * the Candidate_Communication__c record.
     */
    public static String stripQuotedText(String s) {
        if (String.isBlank(s)) return s;
        List<String> lines = s.replace('\r\n', '\n').replace('\r', '\n').split('\n', -1);
        Integer cut = -1;
        for (Integer i = 1; i < lines.size() && cut < 0; i++) {
            String l = lines[i].trim();
            if (l.startsWith('>') || l.startsWith('-----Original Message') || l.startsWith('________________________________')) {
                cut = i;
            } else if (l.startsWithIgnoreCase('On ')) {
                String win = '';
                for (Integer j = i; j < Math.min(lines.size(), i + 4); j++) {
                    win += ' ' + lines[j].trim();
                    if (lines[j].trim().endsWithIgnoreCase('wrote:')) {
                        if (win.contains('@') || win.contains('<')) cut = i;
                        break;
                    }
                }
            } else if (l.startsWithIgnoreCase('From:')) {
                for (Integer j = i + 1; j < Math.min(lines.size(), i + 5); j++) {
                    String n = lines[j].trim();
                    if (n.startsWithIgnoreCase('Sent:') || n.startsWithIgnoreCase('Date:')) { cut = i; break; }
                }
            }
        }
        if (cut < 0) return s;
        List<String> kept = new List<String>();
        for (Integer i = 0; i < cut; i++) kept.add(lines[i]);
        return String.join(kept, '\n').trim();
    }

    public static void post(List<Candidate_Reply_Post__e> events) {
        Map<Id, String> bodyByComm = new Map<Id, String>();
        for (Candidate_Reply_Post__e e : events) {
            if (String.isBlank(e.Communication_Id__c) || String.isBlank(e.Body__c)) continue;
            try {
                bodyByComm.put(Id.valueOf(e.Communication_Id__c), e.Body__c);
            } catch (Exception ex) {
                UtilityClass.createElog(ex, 'CandidateReplyChatterPoster', 'post: bad id ' + e.Communication_Id__c);
            }
        }
        if (bodyByComm.isEmpty()) return;

        List<Candidate_Communication__c> comms = [
            SELECT Id, Candidate_Account__c, Parent_Communication__c FROM Candidate_Communication__c
            WHERE Id IN :bodyByComm.keySet() AND Chatter_Published__c = false AND Candidate_Account__c != null
        ];
        Set<Id> rootIds = new Set<Id>();
        for (Candidate_Communication__c c : comms) {
            if (c.Parent_Communication__c != null) rootIds.add(c.Parent_Communication__c);
        }
        // 17-12-2026: a reply to a conversation that has a Chatter thread is added as a comment under it.
        Map<Id, Id> threads = CandidateChatterThread.threadsFor(rootIds);

        List<FeedComment> comments = new List<FeedComment>();
        List<Id> commentCommIds = new List<Id>();
        List<FeedItem> posts = new List<FeedItem>();
        List<Id> commIds = new List<Id>();
        for (Candidate_Communication__c c : comms) {
            String body = stripQuotedText(bodyByComm.get(c.Id));
            if (c.Parent_Communication__c != null && threads.containsKey(c.Parent_Communication__c)) {
                comments.add(new FeedComment(FeedItemId = threads.get(c.Parent_Communication__c),
                    CommentBody = CandidateChatterThread.asComment(body).left(10000)));
                commentCommIds.add(c.Id);
            } else {
                posts.add(new FeedItem(ParentId = c.Candidate_Account__c, Body = body.left(10000),
                    Type = 'TextPost', Visibility = 'InternalUsers'));
                commIds.add(c.Id);
            }
        }

        List<Candidate_Communication__c> published = new List<Candidate_Communication__c>();
        if (!comments.isEmpty()) {
            Database.SaveResult[] cRes = Database.insert(comments, false);
            for (Integer i = 0; i < cRes.size(); i++) {
                if (cRes[i].isSuccess()) {
                    published.add(new Candidate_Communication__c(Id = commentCommIds[i], Chatter_Published__c = true));
                } else {
                    // the thread could not take the comment: post it on its own instead
                    Candidate_Communication__c c = new Map<Id, Candidate_Communication__c>(comms).get(commentCommIds[i]);
                    posts.add(new FeedItem(ParentId = c.Candidate_Account__c, Body = stripQuotedText(bodyByComm.get(c.Id)).left(10000),
                        Type = 'TextPost', Visibility = 'InternalUsers'));
                    commIds.add(c.Id);
                }
            }
        }

        Database.SaveResult[] results = posts.isEmpty() ? new List<Database.SaveResult>() : Database.insert(posts, false);
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                published.add(new Candidate_Communication__c(Id = commIds[i], Chatter_Published__c = true));
            } else {
                UtilityClass.createElog(new PostException(commIds[i] + ': ' + results[i].getErrors()[0].getMessage()),
                    'CandidateReplyChatterPoster', 'post');
            }
        }
        if (!published.isEmpty()) {
            Database.update(published, false);
        }
    }
}