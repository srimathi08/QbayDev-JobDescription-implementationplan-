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
        if (!ConnectConfigService.isEnabled()) {
            result.success = true;
            return result;
        }
        try {
            String convRef = extractConversationRef(email.subject, email.plainTextBody);
            if (String.isBlank(convRef)) {
                result.success = false;
                result.message = 'Conversation reference [QB-xxxx] was not found in the reply.';
                return result;
            }

            List<Candidate_Communication__c> roots = [
                SELECT Id, Candidate_Account__c, Candidate_Account__r.Name, Candidate_Account__r.Personal_Email__c,
                       Conversation_Ref__c, Subject__c, Recipient__c, Sender__c, Responsible_Recruiter__c,
                       Conversation_Status__c, Reply_Count__c
                FROM Candidate_Communication__c
                WHERE Conversation_Ref__c = :convRef
                  AND Parent_Communication__c = null
                LIMIT 1
            ];
            if (roots.isEmpty()) {
                result.success = false;
                result.message = 'No matching conversation found for reference ' + convRef + '.';
                return result;
            }

            Candidate_Communication__c root = roots[0];
            if (root.Conversation_Status__c == 'Closed') {
                result.success = false;
                result.message = 'Conversation ' + convRef + ' is closed.';
                return result;
            }

            // Verify sender matches expected candidate email to prevent cross-candidate injection
            String senderEmail = AiJson.normalizeEmail(email.fromAddress);
            String expectedEmail = AiJson.normalizeEmail(
                String.isNotBlank(root.Recipient__c) ? root.Recipient__c : root.Candidate_Account__r?.Personal_Email__c
            );
            if (senderEmail == null || expectedEmail == null || senderEmail != expectedEmail) {
                result.success = false;
                result.message = 'Sender address does not match the candidate conversation.';
                return result;
            }

            // Duplicate prevention by Message-Id or deterministic fallback key
            String msgId = String.isNotBlank(email.messageId) ? email.messageId.trim().left(255) : null;
            String dedupeKey = String.isNotBlank(msgId)
                ? ('EMR-' + EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(msgId)))).left(100)
                : ('EMR-' + convRef + '-' + Datetime.now().getTime()).left(100);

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