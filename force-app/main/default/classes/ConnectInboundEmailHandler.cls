/**
 * Isolated Email Reply Fallback handler for iBRAVE Connect.
 * Routes direct candidate email replies carrying [QB-xxxx] to the matching Candidate_Communication__c
 * conversation without modifying parseEmail.cls or existing Resume/JD intake pipelines.
 */
global without sharing class ConnectInboundEmailHandler implements Messaging.InboundEmailHandler {

    private static final Pattern REF_PATTERN = Pattern.compile('\\[(QB-\\d{4,})\\]');
    private static final Set<String> ALLOWED_EXTENSIONS = new Set<String>{ 'pdf', 'doc', 'docx' };

    global Messaging.InboundEmailResult handleInboundEmail(
        Messaging.InboundEmail email,
        Messaging.InboundEnvelope envelope
    ) {
        Messaging.InboundEmailResult result = new Messaging.InboundEmailResult();
        // 17-12-2026: a candidate's reply to a ChatterEmailBridge email ([Ref:<post id>], no [QB-] reference)
        // is added as a comment on that Chatter post. Only for senders who are known candidates.
        try {
            String bridgeSender = AiJson.normalizeEmail(email.fromAddress);
            if (String.isBlank(extractConversationRef(email.subject, email.plainTextBody))
                && isKnownCandidateAddress(bridgeSender)
                && ChatterEmailBridge.handleInboundReply(email, bridgeSender)) {
                result.success = true;
                return result;
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'ConnectInboundEmailHandler', 'bridgeReply');
        }
        if (!ConnectConfigService.isEnabled()) {
            result.success = true;
            return result;
        }
        try {
            String convRef = extractConversationRef(email.subject, email.plainTextBody);
            String senderEmail = AiJson.normalizeEmail(email.fromAddress);

            // 17-12-2026: replies are no longer lost. A missing or unknown [QB-] reference falls back to the
            // sender's latest conversation (or the candidate with that email); a closed conversation is reopened;
            // a reply from another address stays rejected but is shown on the candidate's Chatter as unverified.
            Candidate_Communication__c root = String.isBlank(convRef) ? null : findRoot(convRef);
            if (root == null) {
                root = latestRootForSender(senderEmail);
            }
            Account directCandidate = root == null ? candidateBySender(senderEmail) : null;
            if (root == null && directCandidate == null) {
                logUnmatchedReply(email, senderEmail, convRef);
                result.success = false;
                result.message = UNMATCHED_MESSAGE;
                return result;
            }

            if (root != null) {
                // Verify sender matches expected candidate email to prevent cross-candidate injection
                String expectedEmail = AiJson.normalizeEmail(
                    String.isNotBlank(root.Recipient__c) ? root.Recipient__c : root.Candidate_Account__r?.Personal_Email__c
                );
                if (senderEmail == null || expectedEmail == null || senderEmail != expectedEmail) {
                    postUnverifiedReply(root, email, senderEmail);
                    // 18-12-2026: the recruiter also gets a bell notification to verify it
                    notifyReply(root.Candidate_Account__c,
                        root.Candidate_Account__r != null ? root.Candidate_Account__r.Name : 'Candidate',
                        root.Conversation_Ref__c, email.subject, bodyText(email),
                        root.Responsible_Recruiter__c != null ? root.Responsible_Recruiter__c : root.Sender__c,
                        true, senderEmail);
                    result.success = false;
                    result.message = UNVERIFIED_MESSAGE;
                    return result;
                }
            }

            // Duplicate prevention by Message-Id or deterministic fallback key
            String msgId = String.isNotBlank(email.messageId) ? email.messageId.trim().left(255) : null;
            String dedupeKey = String.isNotBlank(msgId)
                ? ('EMR-' + EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(msgId)))).left(100)
                : ('EMR-' + (root != null ? root.Conversation_Ref__c : String.valueOf(directCandidate.Id)) + '-' + Datetime.now().getTime()).left(100);

            if ([SELECT COUNT() FROM Candidate_Communication__c WHERE Client_Submission_Key__c = :dedupeKey] > 0) {
                result.success = true;
                return result;
            }

            String replyText = String.isNotBlank(email.plainTextBody)
                ? email.plainTextBody.trim()
                : (String.isNotBlank(email.htmlBody) ? email.htmlBody.replaceAll('<[^>]+>', ' ').trim() : '');
            if (String.isBlank(replyText)) {
                replyText = '(Empty email reply)';
            }

            if (root == null) {
                // The candidate has no conversation to attach to: keep the reply on the candidate (shown on Chatter).
                Id candDocId = saveValidAttachment(email, directCandidate.Id);
                insert new Candidate_Communication__c(
                    Candidate_Account__c = directCandidate.Id,
                    Direction__c = 'Inbound',
                    Source__c = 'Email Reply',
                    Channel__c = 'Email',
                    Recipient__c = senderEmail,
                    Subject__c = String.isNotBlank(email.subject) ? email.subject.left(255) : '(No Subject)',
                    Message_Body__c = replyText.left(32768),
                    Sent_Date__c = Datetime.now(),
                    Delivery_Status__c = 'Delivered',
                    Conversation_Status__c = 'Waiting for Recruiter',
                    Email_Message_Id__c = msgId,
                    Client_Submission_Key__c = dedupeKey,
                    Attachment_Document_Ids__c = candDocId != null ? String.valueOf(candDocId) : null
                );
                // 18-12-2026: no conversation, so the candidate's owner gets the bell notification
                notifyReply(directCandidate.Id, directCandidate.Name, null, email.subject, replyText,
                    directCandidate.OwnerId, false, senderEmail);
                result.success = true;
                return result;
            }

            Id attachedDocId = saveValidAttachment(email, root.Candidate_Account__c);

            Candidate_Communication__c inbound = new Candidate_Communication__c(
                Candidate_Account__c = root.Candidate_Account__c,
                Parent_Communication__c = root.Id,
                Conversation_Ref__c = root.Conversation_Ref__c,
                Direction__c = 'Inbound',
                Source__c = 'Email Reply',
                Channel__c = 'Email',
                Recipient__c = senderEmail,
                Subject__c = String.isNotBlank(email.subject) ? email.subject.left(255) : ('Re: ' + root.Subject__c).left(255),
                Message_Body__c = replyText.left(32768),
                Sender__c = root.Responsible_Recruiter__c,
                Responsible_Recruiter__c = root.Responsible_Recruiter__c,
                Sent_Date__c = Datetime.now(),
                Delivery_Status__c = 'Delivered',
                Conversation_Status__c = 'Waiting for Recruiter',
                Email_Message_Id__c = msgId,
                Client_Submission_Key__c = dedupeKey,
                Attachment_Document_Ids__c = attachedDocId != null ? String.valueOf(attachedDocId) : null
            );
            insert inbound;

            Candidate_Communication__c rootUpdate = new Candidate_Communication__c(
                Id = root.Id,
                Conversation_Status__c = 'Waiting for Recruiter',
                Reply_Count__c = (root.Reply_Count__c == null ? 0 : root.Reply_Count__c) + 1,
                Last_Reply_At__c = Datetime.now()
            );
            update rootUpdate;

            ConnectNotificationService.ReplyNotificationInput notif = new ConnectNotificationService.ReplyNotificationInput();
            notif.accountId = root.Candidate_Account__c;
            notif.candidateName = root.Candidate_Account__r != null ? root.Candidate_Account__r.Name : 'Candidate';
            notif.conversationRef = root.Conversation_Ref__c;
            notif.subject = inbound.Subject__c;
            notif.replyPreview = replyText;
            notif.responsibleRecruiterId = root.Responsible_Recruiter__c != null ? root.Responsible_Recruiter__c : root.Sender__c;
            notif.sourceChannel = 'Email Reply';
            ConnectNotificationService.notifyRecruiterOfReply(notif);

            result.success = true;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'ConnectInboundEmailHandler', 'handleInboundEmail');
            result.success = false;
            result.message = 'Unable to process candidate email reply: ' + e.getMessage();
        }
        return result;
    }

    @TestVisible private static final String UNMATCHED_MESSAGE =
        'Thank you for your email. We could not match it to an application, so it was not delivered to a recruiter. '
        + 'Please reply to the original email from the address you applied with, or contact your recruiter directly.';
    @TestVisible private static final String UNVERIFIED_MESSAGE =
        'Thank you for your reply. It was sent from a different email address than the one on your application, '
        + 'so a recruiter will verify it before responding. For faster handling, reply from the address you applied with.';

    private static final String ROOT_FIELDS = 'SELECT Id, Candidate_Account__c, Candidate_Account__r.Name, Candidate_Account__r.Personal_Email__c, '
        + 'Conversation_Ref__c, Subject__c, Recipient__c, Sender__c, Responsible_Recruiter__c, Conversation_Status__c, Reply_Count__c '
        + 'FROM Candidate_Communication__c ';

    private static Candidate_Communication__c findRoot(String convRef) {
        List<Candidate_Communication__c> roots = Database.query(ROOT_FIELDS
            + 'WHERE Conversation_Ref__c = :convRef AND Parent_Communication__c = null LIMIT 1');
        return roots.isEmpty() ? null : roots[0];
    }

    /** The newest conversation sent to this address (used when the reply has no usable [QB-] reference). */
    private static Candidate_Communication__c latestRootForSender(String senderEmail) {
        if (String.isBlank(senderEmail)) return null;
        List<Candidate_Communication__c> roots = Database.query(ROOT_FIELDS
            + 'WHERE Recipient__c = :senderEmail AND Parent_Communication__c = null AND Conversation_Ref__c != null '
            + 'AND Direction__c = \'Outbound\' AND Candidate_Account__c != null ORDER BY CreatedDate DESC LIMIT 1');
        return roots.isEmpty() ? null : roots[0];
    }

    /** True when the address belongs to a candidate Account or candidate Contact (the people ChatterEmailBridge emails). */
    private static Boolean isKnownCandidateAddress(String senderEmail) {
        if (String.isBlank(senderEmail)) return false;
        if ([SELECT COUNT() FROM Account WHERE Personal_Email__c = :senderEmail
             AND (RecordType.DeveloperName = 'Candidates' OR Type = 'Candidate')] > 0) return true;
        return [SELECT COUNT() FROM Contact WHERE (Email = :senderEmail OR Personal_Email__c = :senderEmail)
                AND Candidate_Contact__c = true] > 0;
    }

    /** The one candidate whose Personal Email is this address (none if zero or several). */
    private static Account candidateBySender(String senderEmail) {
        if (String.isBlank(senderEmail)) return null;
        List<Account> found = [
            SELECT Id, Name, OwnerId FROM Account
            WHERE Personal_Email__c = :senderEmail AND RecordType.DeveloperName = 'Candidates'
            LIMIT 2
        ];
        return found.size() == 1 ? found[0] : null;
    }

    /** A reply from an address other than the candidate's: not added to the conversation, but shown on Chatter. */
    private static void postUnverifiedReply(Candidate_Communication__c root, Messaging.InboundEmail email, String senderEmail) {
        try {
            String text = String.isNotBlank(email.plainTextBody) ? email.plainTextBody.trim()
                : (String.isNotBlank(email.htmlBody) ? email.htmlBody.replaceAll('<[^>]+>', ' ').trim() : '(Empty email reply)');
            String body = '[Unverified reply] From: ' + (senderEmail == null ? 'unknown sender' : senderEmail)
                + ' | Subject: ' + (String.isNotBlank(email.subject) ? email.subject : '(No Subject)')
                + '\nMessage: ' + (text.length() > 3000 ? text.left(3000) + ' ... [truncated]' : text)
                + '\nNot sent from the candidate\'s address, so it was not added to the conversation. Please verify before acting.';
            String clean = CandidateReplyChatterPoster.stripQuotedText(body);
            // 17-12-2026: inside the conversation's Chatter thread when it has one
            if (!CandidateChatterThread.comment(root.Id, clean)) {
                insert new FeedItem(ParentId = root.Candidate_Account__c, Body = clean.left(10000),
                    Type = 'TextPost', Visibility = 'InternalUsers');
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'ConnectInboundEmailHandler', 'postUnverifiedReply');
        }
    }

    /** 18-12-2026: bell (and optional email) notification for replies outside a verified conversation. Never throws. */
    private static void notifyReply(Id accountId, String candidateName, String convRef, String subject, String text,
                                    Id recipientId, Boolean unverified, String senderEmail) {
        try {
            ConnectNotificationService.ReplyNotificationInput n = new ConnectNotificationService.ReplyNotificationInput();
            n.accountId = accountId;
            n.candidateName = candidateName;
            n.conversationRef = convRef;
            n.subject = subject;
            n.replyPreview = text;
            n.responsibleRecruiterId = recipientId;
            n.sourceChannel = 'Email Reply';
            n.unverified = unverified;
            n.senderEmail = senderEmail;
            ConnectNotificationService.notifyRecruiterOfReply(n);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'ConnectInboundEmailHandler', 'notifyReply');
        }
    }

    private static String bodyText(Messaging.InboundEmail email) {
        return String.isNotBlank(email.plainTextBody) ? email.plainTextBody.trim()
            : (String.isNotBlank(email.htmlBody) ? email.htmlBody.replaceAll('<[^>]+>', ' ').trim() : '');
    }

    /** A reply that matches no candidate: kept in Error_Log so the team can follow up. */
    private static void logUnmatchedReply(Messaging.InboundEmail email, String senderEmail, String convRef) {
        String text = String.isNotBlank(email.plainTextBody) ? email.plainTextBody : email.htmlBody;
        UtilityClass.createElog(new UnmatchedReplyException('Unmatched candidate reply from ' + senderEmail
            + (convRef != null ? ' (ref ' + convRef + ')' : '') + ' | Subject: ' + email.subject
            + ' | Message: ' + (text == null ? '' : text.left(2000))), 'ConnectInboundEmailHandler', 'unmatchedReply');
    }

    public class UnmatchedReplyException extends Exception {}

    @TestVisible
    private static String extractConversationRef(String subject, String body) {
        for (String text : new List<String>{ subject, body }) {
            if (String.isBlank(text)) continue;
            Matcher m = REF_PATTERN.matcher(text);
            if (m.find()) {
                return m.group(1);
            }
        }
        return null;
    }

    private static Id saveValidAttachment(Messaging.InboundEmail email, Id accountId) {
        if (email.binaryAttachments == null || email.binaryAttachments.isEmpty()) {
            return null;
        }
        Long maxBytes = ((Long) ConnectConfigService.getSettings().maxAttachmentMb) * 1024L * 1024L;
        for (Messaging.InboundEmail.BinaryAttachment att : email.binaryAttachments) {
            if (att == null || att.body == null || String.isBlank(att.fileName)) continue;
            String ext = att.fileName.contains('.') ? att.fileName.substringAfterLast('.').toLowerCase().trim() : '';
            if (!ALLOWED_EXTENSIONS.contains(ext) || att.body.size() > maxBytes) {
                continue;
            }
            ContentVersion cv = new ContentVersion(
                Title = att.fileName.substringBeforeLast('.').left(255),
                PathOnClient = att.fileName.left(255),
                VersionData = att.body,
                FirstPublishLocationId = accountId
            );
            insert cv;
            return [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id LIMIT 1].ContentDocumentId;
        }
        return null;
    }
}