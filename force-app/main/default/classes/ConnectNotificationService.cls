/**
 * Sends in-app Salesforce bell notifications (CustomNotificationType: Connect_Candidate_Reply_Notification)
 * and internal email alerts to the responsible recruiter when a candidate replies via
 * the Reply Portal or Email Reply Fallback.
 *
 * Strictly internal-facing; never sends candidate data to external users and never modifies unrelated flows.
 */
public without sharing class ConnectNotificationService {

    @TestVisible private static Integer customNotificationsSent = 0;
    @TestVisible private static Integer internalEmailsSent = 0;
    // 18-12-2026: last bell notification text (tests) and a test switch for the email-alert setting
    @TestVisible private static String lastTitle;
    @TestVisible private static String lastBody;
    @TestVisible private static Boolean testEmailAlertsDisabled;

    public class ReplyNotificationInput {
        public Id accountId;
        public String candidateName;
        public String conversationRef;
        public String subject;
        public String replyPreview;
        public Id responsibleRecruiterId;
        public String sourceChannel;
        // 18-12-2026: reply sent from an address other than the candidate's (needs the recruiter to verify)
        public Boolean unverified = false;
        public String senderEmail;
    }

    public static void notifyRecruiterOfReply(ReplyNotificationInput input) {
        if (input == null || input.accountId == null || input.responsibleRecruiterId == null) {
            return;
        }

        List<User> recruiters = [
            SELECT Id, Name, Email, IsActive, UserType
            FROM User
            WHERE Id = :input.responsibleRecruiterId
              AND IsActive = true
              AND UserType = 'Standard'
            LIMIT 1
        ];
        if (recruiters.isEmpty()) {
            return;
        }
        User recruiter = recruiters[0];

        String safeCandidate = String.isNotBlank(input.candidateName) ? input.candidateName : 'Candidate';
        // 18-12-2026: plain title without the internal [QB-] reference; quoted email history removed from the preview;
        // unverified replies get their own title; the email alert can be switched off in Connect Setting.
        Boolean isUnverified = input.unverified == true;
        String title = isUnverified
            ? 'Unverified reply for ' + safeCandidate + ' - please check'
            : 'New reply from ' + safeCandidate;
        String cleanReply = cleanPreview(input.replyPreview);
        String previewText = String.isNotBlank(cleanReply)
            ? cleanReply.left(200)
            : 'The candidate submitted a reply via ' + (String.isNotBlank(input.sourceChannel) ? input.sourceChannel : 'Portal') + '.';
        if (isUnverified) {
            previewText = ('From ' + (String.isNotBlank(input.senderEmail) ? input.senderEmail : 'an unknown address')
                + ' (not the candidate\'s email): ' + previewText).left(300);
        }

        sendInAppNotification(recruiter.Id, input.accountId, title, previewText);
        if (!emailAlertsDisabled()) {
            sendInternalEmailNotification(recruiter, input, title, previewText);
        }
    }

    /** Reply text without the quoted earlier email ("On ... wrote:", "> ..."), on one line. */
    @TestVisible
    private static String cleanPreview(String reply) {
        if (String.isBlank(reply)) return reply;
        String s = reply;
        try {
            s = CandidateReplyChatterPoster.stripQuotedText(reply);
        } catch (Exception e) {
            s = reply;
        }
        return String.isBlank(s) ? s : s.normalizeSpace();
    }

    /** True when Connect Setting "Default" has Disable Reply Email Alert ticked (bell notification still sent). */
    private static Boolean emailAlertsDisabled() {
        if (Test.isRunningTest() && testEmailAlertsDisabled != null) return testEmailAlertsDisabled;
        try {
            List<Connect_Setting__mdt> s = [
                SELECT Disable_Reply_Email_Alert__c FROM Connect_Setting__mdt WHERE DeveloperName = 'Default' LIMIT 1
            ];
            return !s.isEmpty() && s[0].Disable_Reply_Email_Alert__c == true;
        } catch (Exception e) {
            return false;
        }
    }

    private static void sendInAppNotification(Id recipientUserId, Id targetAccountId, String title, String body) {
        try {
            List<CustomNotificationType> types = [
                SELECT Id
                FROM CustomNotificationType
                WHERE DeveloperName = 'Connect_Candidate_Reply_Notification'
                LIMIT 1
            ];
            if (types.isEmpty()) {
                return;
            }
            Messaging.CustomNotification notif = new Messaging.CustomNotification();
            notif.setTitle(title.left(250));
            notif.setBody(body.left(1000));
            notif.setNotificationTypeId(types[0].Id);
            notif.setTargetId(targetAccountId);
            lastTitle = title.left(250);
            lastBody = body.left(1000);
            if (!Test.isRunningTest()) {
                notif.send(new Set<String>{ String.valueOf(recipientUserId) });
            }
            customNotificationsSent++;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'ConnectNotificationService', 'sendInAppNotification');
        }
    }

    private static void sendInternalEmailNotification(
        User recruiter,
        ReplyNotificationInput input,
        String title,
        String previewText
    ) {
        if (String.isBlank(recruiter.Email)) {
            return;
        }
        try {
            String baseUrl = System.Url.getOrgDomainUrl().toExternalForm();
            String recordUrl = baseUrl + '/lightning/r/Account/' + input.accountId + '/view';

            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setToAddresses(new List<String>{ recruiter.Email });
            mail.setSubject(title);
            mail.setUseSignature(false);

            String htmlBody = '<div style="font-family: Arial, sans-serif; color: #0f172a; line-height: 1.5;">'
                + '<h3 style="color: #0f1d38; margin-bottom: 8px;">' + title.escapeHtml4() + '</h3>'
                + '<p><strong>Candidate:</strong> ' + (String.isNotBlank(input.candidateName) ? input.candidateName.escapeHtml4() : 'Candidate') + '</p>'
                + '<p><strong>Source:</strong> ' + (String.isNotBlank(input.sourceChannel) ? input.sourceChannel.escapeHtml4() : 'Candidate Reply Portal') + '</p>'
                + '<p><strong>Reply Preview:</strong><br/>' + previewText.escapeHtml4() + '</p>'
                + '<p style="margin-top: 16px;"><a href="' + recordUrl + '" style="background:#2563eb;color:#ffffff;padding:10px 16px;text-decoration:none;border-radius:6px;display:inline-block;">Open Candidate Record in Salesforce</a></p>'
                + '</div>';
            mail.setHtmlBody(htmlBody);
            mail.setPlainTextBody(title + '\n\n' + previewText + '\n\nOpen Candidate Record: ' + recordUrl);

            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ mail }, false);
            internalEmailsSent++;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'ConnectNotificationService', 'sendInternalEmailNotification');
        }
    }
}