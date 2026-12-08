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

    public class ReplyNotificationInput {
        public Id accountId;
        public String candidateName;
        public String conversationRef;
        public String subject;
        public String replyPreview;
        public Id responsibleRecruiterId;
        public String sourceChannel;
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
        String refLabel = String.isNotBlank(input.conversationRef) ? '[' + input.conversationRef + '] ' : '';
        String title = refLabel + 'New Reply from ' + safeCandidate;
        String previewText = String.isNotBlank(input.replyPreview)
            ? input.replyPreview.left(200)
            : 'The candidate submitted a reply via ' + (String.isNotBlank(input.sourceChannel) ? input.sourceChannel : 'Portal') + '.';

        sendInAppNotification(recruiter.Id, input.accountId, title, previewText);
        sendInternalEmailNotification(recruiter, input, title, previewText);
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