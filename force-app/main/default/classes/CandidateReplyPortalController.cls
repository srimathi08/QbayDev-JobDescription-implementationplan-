/**
 * Public Guest controller for CandidateReplyPage on CandidatePortal.
 *
 * Security Justification for `without sharing`:
 *   CandidatePortal Site Guest User is intentionally granted ZERO object/field permissions
 *   on Account, Contact, FeedItem, or Candidate_Communication__c. This controller scopes every
 *   read and write exclusively by the SHA-256 hash of a 256-bit random token (Reply_Token_Hash__c),
 *   enforcing expiry, revocation, closed-conversation blocking, rate limiting, duplicate-submit
 *   prevention, and attachment type/size validation without exposing Account IDs or internal Chatter.
 */
public without sharing class CandidateReplyPortalController {

    private static final Set<String> ALLOWED_EXTENSIONS = new Set<String>{ 'pdf', 'doc', 'docx' };
    private static final Integer MAX_REPLY_CHARS = 10000;

    public class PortalMessageView {
        public String senderLabel { get; set; }
        public String body { get; set; }
        public String timestampLabel { get; set; }
        public Boolean isCandidate { get; set; }
        public Boolean hasAttachment { get; set; }
    }

    public String tokenParam { get; set; }
    public String submissionNonce { get; set; }
    public String replyBody { get; set; }
    public transient Blob attachmentBody { get; set; }
    public String attachmentFileName { get; set; }
    public String attachmentContentType { get; set; }

    public Boolean isValidLink { get; private set; }
    public Boolean isSubmitted { get; private set; }
    public String errorMessage { get; private set; }
    public String successMessage { get; private set; }
    public String candidateFirstName { get; private set; }
    public String conversationRef { get; private set; }
    public String conversationSubject { get; private set; }
    public List<PortalMessageView> threadMessages { get; private set; }

    @TestVisible private Id activeRootId;

    public CandidateReplyPortalController() {
        isValidLink = false;
        isSubmitted = false;
        threadMessages = new List<PortalMessageView>();
        tokenParam = ApexPages.currentPage() != null ? ApexPages.currentPage().getParameters().get('token') : null;
        regenerateNonce();
        loadConversation();
    }

    public PageReference loadConversation() {
        isValidLink = false;
        errorMessage = null;
        threadMessages = new List<PortalMessageView>();

        if (!ConnectConfigService.isEnabled()) {
            errorMessage = 'The candidate reply portal is currently unavailable.';
            return null;
        }
        if (String.isBlank(tokenParam)) {
            errorMessage = 'Invalid or missing reply link.';
            return null;
        }

        String tokenHash = ConnectTokenService.hashToken(tokenParam);
        Candidate_Communication__c root = queryRootByHash(tokenHash);
        String validationErr = ConnectTokenService.validateRootRecord(root);
        if (validationErr != null) {
            errorMessage = validationErr;
            return null;
        }

        activeRootId = root.Id;
        conversationRef = root.Conversation_Ref__c;
        conversationSubject = stripRefPrefix(root.Subject__c, root.Conversation_Ref__c);
        String fullName = root.Candidate_Account__r != null ? root.Candidate_Account__r.Name : 'Candidate';
        candidateFirstName = (String.isNotBlank(fullName) && fullName.contains(' '))
            ? fullName.substringBefore(' ')
            : fullName;

        for (Candidate_Communication__c msg : [
            SELECT Direction__c, Message_Body__c, Sent_Date__c, CreatedDate, Attachment_Document_Ids__c
            FROM Candidate_Communication__c
            WHERE Candidate_Account__c = :root.Candidate_Account__c
              AND Conversation_Ref__c = :root.Conversation_Ref__c
            ORDER BY Sent_Date__c ASC NULLS LAST, CreatedDate ASC
            LIMIT 100
        ]) {
            PortalMessageView pm = new PortalMessageView();
            pm.isCandidate = (msg.Direction__c == 'Inbound');
            pm.senderLabel = pm.isCandidate ? 'You' : 'QuadroBay Recruiting Team';
            pm.body = msg.Message_Body__c;
            Datetime dt = msg.Sent_Date__c != null ? msg.Sent_Date__c : msg.CreatedDate;
            pm.timestampLabel = dt != null ? dt.format('dd MMM yyyy, h:mm a') : '';
            pm.hasAttachment = String.isNotBlank(msg.Attachment_Document_Ids__c);
            threadMessages.add(pm);
        }

        isValidLink = true;
        return null;
    }

    public PageReference submitReply() {
        errorMessage = null;
        successMessage = null;
        isSubmitted = false;

        if (!ConnectConfigService.isEnabled()) {
            errorMessage = 'The candidate reply portal is currently unavailable.';
            return null;
        }

        String tokenHash = ConnectTokenService.hashToken(tokenParam);
        Candidate_Communication__c root = queryRootByHash(tokenHash);
        String validationErr = ConnectTokenService.validateRootRecord(root);
        if (validationErr != null) {
            isValidLink = false;
            errorMessage = validationErr;
            return null;
        }

        String trimmedReply = replyBody != null ? replyBody.trim() : '';
        if (String.isBlank(trimmedReply)) {
            errorMessage = 'Please enter your reply message before submitting.';
            return null;
        }
        if (trimmedReply.length() > MAX_REPLY_CHARS) {
            errorMessage = 'Your reply exceeds the maximum length of ' + MAX_REPLY_CHARS + ' characters.';
            return null;
        }

        // Duplicate submission guard via form nonce
        if (String.isBlank(submissionNonce)) {
            errorMessage = 'Duplicate or invalid form submission. Please refresh the page and try again.';
            return null;
        }
        String dedupeKey = ('PRT-' + tokenHash.left(20) + '-' + submissionNonce).left(100);
        if ([SELECT COUNT() FROM Candidate_Communication__c WHERE Client_Submission_Key__c = :dedupeKey] > 0) {
            errorMessage = 'This reply has already been submitted.';
            return null;
        }

        // Rate limiting per conversation within the last 60 minutes
        ConnectConfigService.Settings cfg = ConnectConfigService.getSettings();
        Datetime oneHourAgo = Datetime.now().addHours(-1);
        Integer recentReplies = [
            SELECT COUNT()
            FROM Candidate_Communication__c
            WHERE Candidate_Account__c = :root.Candidate_Account__c
              AND Conversation_Ref__c = :root.Conversation_Ref__c
              AND Direction__c = 'Inbound'
              AND CreatedDate >= :oneHourAgo
        ];
        if (recentReplies >= cfg.maxRepliesPerHour) {
            errorMessage = 'Rate limit exceeded. Please wait before submitting additional replies.';
            return null;
        }

        // Validate optional updated resume attachment
        Id attachedDocId;
        if (attachmentBody != null && attachmentBody.size() > 0) {
            String ext = (String.isNotBlank(attachmentFileName) && attachmentFileName.contains('.'))
                ? attachmentFileName.substringAfterLast('.').toLowerCase().trim()
                : '';
            if (!ALLOWED_EXTENSIONS.contains(ext)) {
                errorMessage = 'Unsupported attachment file type. Please upload a PDF, DOC, or DOCX file.';
                return null;
            }
            Long maxBytes = ((Long) cfg.maxAttachmentMb) * 1024L * 1024L;
            if (attachmentBody.size() > maxBytes) {
                errorMessage = 'Attachment exceeds the maximum allowed size of ' + cfg.maxAttachmentMb + ' MB.';
                return null;
            }

            String safeFileName = attachmentFileName.replaceAll('[^a-zA-Z0-9._\\- ]', '_').left(255);
            String title = safeFileName.contains('.') ? safeFileName.substringBeforeLast('.') : safeFileName;
            ContentVersion cv = new ContentVersion(
                Title = title.left(255),
                PathOnClient = safeFileName,
                VersionData = attachmentBody,
                FirstPublishLocationId = root.Candidate_Account__c
            );
            insert cv;
            attachedDocId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id LIMIT 1].ContentDocumentId;
        }

        Savepoint sp = Database.setSavepoint();
        try {
            Candidate_Communication__c inbound = new Candidate_Communication__c(
                Candidate_Account__c = root.Candidate_Account__c,
                Parent_Communication__c = root.Id,
                Conversation_Ref__c = root.Conversation_Ref__c,
                Direction__c = 'Inbound',
                Source__c = 'Candidate Reply Portal',
                Channel__c = 'Email',
                Recipient__c = root.Recipient__c,
                Subject__c = ('Re: ' + stripRefPrefix(root.Subject__c, root.Conversation_Ref__c)).left(255),
                Message_Body__c = trimmedReply.left(32768),
                Sender__c = root.Responsible_Recruiter__c,
                Responsible_Recruiter__c = root.Responsible_Recruiter__c,
                Sent_Date__c = Datetime.now(),
                Delivery_Status__c = 'Delivered',
                Conversation_Status__c = 'Waiting for Recruiter',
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
            notif.subject = root.Subject__c;
            notif.replyPreview = trimmedReply;
            notif.responsibleRecruiterId = root.Responsible_Recruiter__c != null ? root.Responsible_Recruiter__c : root.Sender__c;
            notif.sourceChannel = 'Candidate Reply Portal';
            ConnectNotificationService.notifyRecruiterOfReply(notif);

            replyBody = '';
            attachmentBody = null;
            attachmentFileName = null;
            regenerateNonce();
            loadConversation();
            isSubmitted = true;
            successMessage = 'Thank you! Your response has been securely delivered to our recruiting team.';
        } catch (Exception e) {
            Database.rollback(sp);
            UtilityClass.createElog(e, 'CandidateReplyPortalController', 'submitReply');
            errorMessage = 'We could not submit your reply right now. Please try again.';
        }
        return null;
    }

    private Candidate_Communication__c queryRootByHash(String tokenHash) {
        if (String.isBlank(tokenHash)) {
            return null;
        }
        List<Candidate_Communication__c> rows = [
            SELECT Id, Candidate_Account__c, Candidate_Account__r.Name, Conversation_Ref__c,
                   Subject__c, Recipient__c, Sender__c, Responsible_Recruiter__c,
                   Conversation_Status__c, Reply_Token_Expires_At__c, Reply_Token_Revoked__c,
                   Reply_Count__c
            FROM Candidate_Communication__c
            WHERE Reply_Token_Hash__c = :tokenHash
              AND Direction__c = 'Outbound'
              AND Parent_Communication__c = null
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    private void regenerateNonce() {
        submissionNonce = EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(32);
    }

    private static String stripRefPrefix(String subject, String ref) {
        if (String.isBlank(subject)) return 'Candidate Conversation';
        if (String.isNotBlank(ref)) {
            return subject.replace('[' + ref + ']', '').trim();
        }
        return subject.trim();
    }
}