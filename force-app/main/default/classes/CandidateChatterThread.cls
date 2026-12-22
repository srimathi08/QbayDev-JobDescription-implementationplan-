/**
 * Chatter conversation threads for candidate emails (17-12-2026).
 * Sending an email starts a thread (an "[Email sent]" post, or the post a Flow already made); the post's id is
 * kept on the conversation root (Candidate_Communication__c.Chatter_Thread_Id__c). Candidate replies and
 * follow-up emails are then added as comments under that post, so the feed reads as one conversation.
 * Never throws: a Chatter problem must not stop an email or a reply from being saved.
 */
public without sharing class CandidateChatterThread {

    public static final Integer PREVIEW_CHARS = 600;

    /** Posts "[Email sent] To: x | Subject: y" + preview on the candidate and links it to the conversation root. */
    public static Id start(Id accountId, Id rootId, String toAddress, String subject, String bodyText) {
        if (accountId == null) return null;
        try {
            FeedItem fi = new FeedItem(ParentId = accountId, Type = 'TextPost', Visibility = 'InternalUsers',
                Body = ('[Email sent] To: ' + toAddress + ' | Subject: ' + subject + '\n' + preview(bodyText)).left(10000));
            insert fi;
            link(rootId, fi.Id);
            return fi.Id;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateChatterThread', 'start');
            return null;
        }
    }

    /** Remembers which Chatter post is the conversation's thread. */
    public static void link(Id rootId, String feedItemId) {
        if (rootId == null || String.isBlank(feedItemId)) return;
        try {
            update new Candidate_Communication__c(Id = rootId, Chatter_Thread_Id__c = feedItemId.left(18));
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateChatterThread', 'link');
        }
    }

    /** Bulk version of link: conversation root id -> Chatter post id. */
    public static void linkAll(Map<Id, String> threadByRoot) {
        if (threadByRoot == null || threadByRoot.isEmpty()) return;
        List<Candidate_Communication__c> ups = new List<Candidate_Communication__c>();
        for (Id rootId : threadByRoot.keySet()) {
            if (String.isNotBlank(threadByRoot.get(rootId))) {
                ups.add(new Candidate_Communication__c(Id = rootId, Chatter_Thread_Id__c = threadByRoot.get(rootId).left(18)));
            }
        }
        for (Database.SaveResult sr : Database.update(ups, false)) {
            if (!sr.isSuccess()) {
                UtilityClass.createElog(new DmlException(sr.getErrors()[0].getMessage()), 'CandidateChatterThread', 'linkAll');
            }
        }
    }

    /** Adds a comment to the conversation's thread. False when the conversation has no thread (or it was deleted). */
    public static Boolean comment(Id rootId, String text) {
        Map<Id, Id> threads = threadsFor(new Set<Id>{ rootId });
        if (!threads.containsKey(rootId) || String.isBlank(text)) return false;
        try {
            insert new FeedComment(FeedItemId = threads.get(rootId), CommentBody = text.left(10000));
            return true;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateChatterThread', 'comment');
            return false;
        }
    }

    /** Conversation root id -> existing thread post id, for the roots that have one. */
    public static Map<Id, Id> threadsFor(Set<Id> rootIds) {
        Map<Id, Id> out = new Map<Id, Id>();
        if (rootIds == null || rootIds.isEmpty()) return out;
        try {
            Map<Id, Id> wanted = new Map<Id, Id>();
            for (Candidate_Communication__c r : [
                SELECT Id, Chatter_Thread_Id__c FROM Candidate_Communication__c
                WHERE Id IN :rootIds AND Chatter_Thread_Id__c != null
            ]) {
                try { wanted.put(r.Id, Id.valueOf(r.Chatter_Thread_Id__c)); } catch (Exception badId) {}
            }
            if (wanted.isEmpty()) return out;
            Set<Id> existing = new Set<Id>();
            for (FeedItem fi : [SELECT Id FROM FeedItem WHERE Id IN :new Set<Id>(wanted.values())]) existing.add(fi.Id);
            for (Id rootId : wanted.keySet()) {
                if (existing.contains(wanted.get(rootId))) out.put(rootId, wanted.get(rootId));
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateChatterThread', 'threadsFor');
        }
        return out;
    }

    /** "[Candidate reply] Subject: s\nMessage: m" -> "[Candidate reply] m" (the thread already shows the subject). */
    public static String asComment(String postBody) {
        if (String.isBlank(postBody)) return postBody;
        String tag = postBody.startsWith('[') ? postBody.substringBefore(']') + ']' : '';
        return postBody.contains('\nMessage: ') ? (tag + ' ' + postBody.substringAfter('\nMessage: ')).trim() : postBody;
    }

    public static String preview(String text) {
        if (String.isBlank(text)) return '';
        String t = text.trim();
        return t.length() > PREVIEW_CHARS ? t.left(PREVIEW_CHARS) + ' ...' : t;
    }
}