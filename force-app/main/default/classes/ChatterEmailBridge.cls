/**
 * Two-way Chatter <-> Candidate Email bridge for Account, Opportunity, and Candidate 360.
 * - Outbound: When a Chatter post on Account or Opportunity mentions a Candidate's email,
 *   sends an email to that candidate with Reply-To set to the org's Inbound Email Service
 *   and embeds [Ref:<FeedItemId>] so replies thread back onto the exact Chatter post.
 * - Inbound: When parseEmail receives a reply containing [Ref:<FeedItemId>], strips quoted
 *   thread history and posts the candidate's reply as a FeedComment on that FeedItem.
 */
public without sharing class ChatterEmailBridge {

    private static final Pattern EMAIL_PAT = Pattern.compile('(?i)([A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,})');
    private static final Pattern REF_PAT   = Pattern.compile('\\[Ref:([a-zA-Z0-9]{15,18})\\]');

    @TestVisible private static Integer emailsSentInTest = 0;
    // 18-12-2026: Chatter is internal. Posts are emailed to candidates only when Connect Setting
    // "Chatter Email Bridge" is ticked (off by default); candidate emails go through Conversations instead.
    @TestVisible private static Boolean testBridgeEnabled;
    @TestVisible private static final String NOT_EMAILED_NOTE =
        'Not emailed: Chatter is for the team only. To email the candidate, use Conversations > Write an email on the candidate record.';

    @TestVisible
    private static Boolean outboundEnabled() {
        if (Test.isRunningTest() && testBridgeEnabled != null) return testBridgeEnabled;
        try {
            List<Connect_Setting__mdt> s = [
                SELECT Chatter_Email_Bridge__c FROM Connect_Setting__mdt WHERE DeveloperName = 'Default' LIMIT 1
            ];
            return !s.isEmpty() && s[0].Chatter_Email_Bridge__c == true;
        } catch (Exception e) {
            return false;
        }
    }

    /** Called from ChatterFeedItemTrigger (after insert). */
    public static void onAfterInsert(List<FeedItem> posts) {
        if (posts == null || posts.isEmpty()) return;

        List<FeedItem> relevant = new List<FeedItem>();
        Set<Id> parentIds = new Set<Id>();
        Set<String> candidateEmails = new Set<String>();
        Map<Id, List<String>> emailsByPost = new Map<Id, List<String>>();

        for (FeedItem p : posts) {
            if (p.ParentId == null || String.isBlank(p.Body)) continue;
            String objName = String.valueOf(p.ParentId.getSObjectType());
            if (objName != 'Account' && objName != 'Opportunity') continue;

            String plain = stripHtml(p.Body);
            if (plain.contains('[Ref:') || plain.startsWithIgnoreCase('Email sent to ') || plain.startsWithIgnoreCase('Reply from ')
                || plain.startsWith('Not emailed: ')) {
                continue;
            }
            // 17-12-2026: automatic system posts (candidate replies, intake, match, shortlist, interview, updates)
            // are records of what happened, not messages to the candidate: never email them.
            if (isAutomaticPost(plain)) {
                continue;
            }
            List<String> found = extractEmails(plain);
            if (found.isEmpty()) continue;

            relevant.add(p);
            parentIds.add(p.ParentId);
            emailsByPost.put(p.Id, found);
            candidateEmails.addAll(found);
        }
        if (relevant.isEmpty()) return;

        // Match only emails belonging to actual Candidates in Salesforce
        Map<String, String> validCandEmails = new Map<String, String>();
        for (Account a : [
            SELECT Id, Name, Personal_Email__c
            FROM Account
            WHERE Personal_Email__c IN :candidateEmails
              AND (RecordType.DeveloperName = 'Candidates' OR Type = 'Candidate')
        ]) {
            if (String.isNotBlank(a.Personal_Email__c)) {
                validCandEmails.put(a.Personal_Email__c.trim().toLowerCase(), a.Name);
            }
        }
        for (Contact c : [
            SELECT Id, Name, Email, Personal_Email__c
            FROM Contact
            WHERE (Email IN :candidateEmails OR Personal_Email__c IN :candidateEmails)
              AND Candidate_Contact__c = true
        ]) {
            if (String.isNotBlank(c.Email) && candidateEmails.contains(c.Email.trim().toLowerCase())) {
                validCandEmails.put(c.Email.trim().toLowerCase(), c.Name);
            }
            if (String.isNotBlank(c.Personal_Email__c) && candidateEmails.contains(c.Personal_Email__c.trim().toLowerCase())) {
                validCandEmails.put(c.Personal_Email__c.trim().toLowerCase(), c.Name);
            }
        }
        if (validCandEmails.isEmpty()) return;

        if (!outboundEnabled()) {
            // 18-12-2026: nothing is emailed; the author sees a short internal note on the post instead
            List<FeedComment> notes = new List<FeedComment>();
            for (FeedItem p : relevant) {
                for (String em : emailsByPost.get(p.Id)) {
                    if (validCandEmails.containsKey(em)) {
                        notes.add(new FeedComment(FeedItemId = p.Id, CommentBody = NOT_EMAILED_NOTE));
                        break;
                    }
                }
            }
            try {
                if (!notes.isEmpty()) insert notes;
            } catch (Exception e) {
                UtilityClass.createElog(e, 'ChatterEmailBridge', 'notEmailedNote');
            }
            return;
        }

        Map<Id, String> parentNames = loadParentNames(parentIds);
        String replyToAddr = resolveInboundServiceAddress();

        List<Messaging.SingleEmailMessage> outbound = new List<Messaging.SingleEmailMessage>();
        List<FeedComment> statusComments = new List<FeedComment>();

        for (FeedItem p : relevant) {
            List<String> toList = new List<String>();
            for (String em : emailsByPost.get(p.Id)) {
                if (validCandEmails.containsKey(em) && !toList.contains(em)) {
                    toList.add(em);
                }
            }
            if (toList.isEmpty()) continue;

            String recName = parentNames.containsKey(p.ParentId) ? parentNames.get(p.ParentId) : 'Quadrobay Update';
            String cleanMsg = stripHtml(p.Body);
            String refTag = '[Ref:' + p.Id + ']';

            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setToAddresses(toList);
            if (String.isNotBlank(replyToAddr)) {
                mail.setReplyTo(replyToAddr);
            }
            mail.setSubject('Re: ' + recName + ' ' + refTag);
            mail.setPlainTextBody(
                cleanMsg
                + '\n\n---\nReply directly to this email to respond on Salesforce Chatter.\n'
                + refTag
            );
            mail.setSaveAsActivity(false);
            outbound.add(mail);

            statusComments.add(new FeedComment(
                FeedItemId = p.Id,
                CommentBody = 'Email sent to ' + String.join(toList, ', ')
            ));
        }

        if (!outbound.isEmpty()) {
            try {
                if (Test.isRunningTest()) {
                    emailsSentInTest += outbound.size();
                } else {
                    Messaging.sendEmail(outbound, false);
                }
                insert statusComments;
            } catch (Exception e) {
                UtilityClass.createElog(e, 'ChatterEmailBridge', 'onAfterInsert');
            }
        }
    }

    /**
     * Checks an inbound email for [Ref:<FeedItemId>]. If present and valid, posts the reply
     * as a FeedComment on that FeedItem and returns true so parseEmail skips resume/JD intake.
     */
    public static Boolean handleInboundReply(Messaging.InboundEmail email, String fromAddress) {
        if (email == null) return false;
        Id feedItemId = extractRefId(email.subject);
        if (feedItemId == null) feedItemId = extractRefId(email.plainTextBody);
        if (feedItemId == null) feedItemId = extractRefId(email.htmlBody);
        if (feedItemId == null) return false;

        List<FeedItem> items = [SELECT Id, ParentId FROM FeedItem WHERE Id = :feedItemId LIMIT 1];
        if (items.isEmpty()) return false;
        FeedItem fi = items[0];

        String rawBody = String.isNotBlank(email.plainTextBody)
            ? email.plainTextBody
            : stripHtml(email.htmlBody);
        String cleanReply = stripQuotedHistory(rawBody);
        if (String.isBlank(cleanReply)) {
            cleanReply = '(Empty reply body)';
        }

        String senderLabel = String.isNotBlank(email.fromName)
            ? (email.fromName.trim() + (String.isNotBlank(fromAddress) ? ' (' + fromAddress + ')' : ''))
            : (String.isNotBlank(fromAddress) ? fromAddress : 'Candidate');

        insert new FeedComment(
            FeedItemId = fi.Id,
            CommentBody = ('Reply from ' + senderLabel + ':\n\n' + cleanReply).left(10000)
        );

        if (email.binaryAttachments != null && !email.binaryAttachments.isEmpty() && fi.ParentId != null) {
            List<ContentVersion> files = new List<ContentVersion>();
            for (Messaging.InboundEmail.BinaryAttachment att : email.binaryAttachments) {
                if (att == null || att.body == null || att.body.size() == 0) continue;
                String fn = String.isNotBlank(att.fileName) ? att.fileName : 'EmailReplyAttachment';
                files.add(new ContentVersion(
                    Title = fn.left(255),
                    PathOnClient = fn,
                    VersionData = att.body,
                    FirstPublishLocationId = fi.ParentId
                ));
            }
            if (!files.isEmpty()) {
                Database.insert(files, false);
            }
        }
        return true;
    }

    private static final Pattern AUTO_POST_PAT = Pattern.compile(
        '(?i)^\\[(Candidate reply|Unverified reply|Candidate email|From email|Email sent|Matched|Shortlisted|Interview[^\\]]*)\\].*|^\\[[^\\]]+\\] #FollowUp.*');

    /** True for posts written by our automations; they all start with a fixed [tag]. */
    @TestVisible
    private static Boolean isAutomaticPost(String plain) {
        if (String.isBlank(plain)) return false;
        String firstLine = plain.trim().split('\n')[0].trim();
        return AUTO_POST_PAT.matcher(firstLine).matches();
    }

    private static Map<Id, String> loadParentNames(Set<Id> parentIds) {
        Map<Id, String> out = new Map<Id, String>();
        Set<Id> accIds = new Set<Id>();
        Set<Id> oppIds = new Set<Id>();
        for (Id pid : parentIds) {
            if (pid.getSObjectType() == Account.SObjectType) accIds.add(pid);
            else if (pid.getSObjectType() == Opportunity.SObjectType) oppIds.add(pid);
        }
        if (!accIds.isEmpty()) {
            for (Account a : [SELECT Id, Name FROM Account WHERE Id IN :accIds]) out.put(a.Id, a.Name);
        }
        if (!oppIds.isEmpty()) {
            for (Opportunity o : [SELECT Id, Name FROM Opportunity WHERE Id IN :oppIds]) out.put(o.Id, o.Name);
        }
        return out;
    }

    /**
     * 17-12-2026: prefers the "Candidate_Replies" email service, which accepts any sender and hands
     * [Ref:] replies back to handleInboundReply. The "Service" (resume/JD intake) address only accepts
     * team senders, so candidate replies sent there bounced. Falls back to "Service" as before.
     */
    @TestVisible
    private static String resolveInboundServiceAddress() {
        String fallback = null;
        for (EmailServicesAddress a : [
            SELECT LocalPart, EmailDomainName, Function.FunctionName, Function.IsActive
            FROM EmailServicesAddress
            WHERE IsActive = true
              AND Function.FunctionName IN ('Candidate_Replies', 'Service')
        ]) {
            if (String.isBlank(a.LocalPart) || String.isBlank(a.EmailDomainName)) continue;
            String addr = a.LocalPart + '@' + a.EmailDomainName;
            if (a.Function.FunctionName == 'Candidate_Replies' && a.Function.IsActive == true) return addr;
            if (a.Function.FunctionName == 'Service') fallback = addr;
        }
        return fallback;
    }

    @TestVisible
    private static Id extractRefId(String text) {
        if (String.isBlank(text)) return null;
        Matcher m = REF_PAT.matcher(text);
        if (!m.find()) return null;
        try {
            return Id.valueOf(m.group(1));
        } catch (Exception e) {
            return null;
        }
    }

    @TestVisible
    private static List<String> extractEmails(String text) {
        List<String> out = new List<String>();
        if (String.isBlank(text)) return out;
        Matcher m = EMAIL_PAT.matcher(text);
        while (m.find()) {
            String em = m.group(1).trim().toLowerCase();
            if (!out.contains(em)) out.add(em);
        }
        return out;
    }

    @TestVisible
    private static String stripHtml(String s) {
        if (String.isBlank(s)) return '';
        return s.replaceAll('(?i)<br\\s*/?>', '\n')
                .replaceAll('(?i)</p>', '\n')
                .replaceAll('<[^>]+>', '')
                .replace('&nbsp;', ' ')
                .replace('&amp;', '&')
                .trim();
    }

    @TestVisible
    private static String stripQuotedHistory(String raw) {
        if (String.isBlank(raw)) return '';
        List<String> kept = new List<String>();
        for (String line : raw.replace('\r\n', '\n').replace('\r', '\n').split('\n')) {
            String t = line.trim();
            if (t.startsWith('>')) break;
            if (t.startsWith('-----Original Message-----')) break;
            if (t.startsWith('________________________________')) break;
            if (Pattern.matches('(?i)^On .+ wrote:$', t)) break;
            if (t.startsWith('[Ref:') && t.endsWith(']')) continue;
            if (t == '---' || t == 'Reply directly to this email to respond on Salesforce Chatter.') continue;
            kept.add(line);
        }
        return String.join(kept, '\n').trim();
    }
}