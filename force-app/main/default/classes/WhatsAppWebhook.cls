/**
 * @class WhatsAppWebhook
 * @desc
 *   Handles inbound webhook requests from WhatsApp Business API via Meta/Facebook Webhooks.
 *   Follows the shared intake pipeline used by Email and UI Upload:
 *     WhatsAppWebhook (authorize @quadrobay.com user + save Service__c)
 *       -> WhatsApp_Intake_Event__e (switch from Site Guest User to licensed internal user)
 *       -> IntakeRouter (identify Resume vs JD)
 *       -> IntakeProcessor (create Candidate or JD/Opportunity records)
 *
 *   - GET: verification challenge using System.Label.WHATSAPP_VERIFY_TOKEN
 *   - POST: validates HMAC SHA-256 signature, checks active internal @quadrobay.com User
 *     by phone number (when Restrict_WhatsApp_To_Internal__c is enabled), deduplicates by
 *     message ID (Request_Key__c), downloads supported documents (PDF/DOCX) before DML,
 *     converts long text messages to PDF, populates File_Checksum__c, and publishes
 *     WhatsApp_Intake_Event__e.
 *   - Trigger helper onServiceAfterUpdate(): sends final WhatsApp summary once processing finishes.
 *
 * @urlMapping /whatsapp/webhooks/v1/*
 */
@RestResource(urlMapping='/whatsapp/webhooks/v1/*')
global without sharing class WhatsAppWebhook {

    public static final String CHANNEL = 'WhatsApp';
    private static final String SIGNATURE_VALID_MESSAGE     = 'Signature Verified';
    private static final String SIGNATURE_NOT_VALID_MESSAGE = 'Signature could not be verified';
    private static final String DEFAULT_INTERNAL_DOMAIN     = 'quadrobay.com';

    public static final String DEFAULT_RECEIPT_DOC  = 'Thank you! We have received your document ({0}) and queued it for processing.';
    public static final String DEFAULT_RECEIPT_MSG  = 'Thank you! We have received your message and queued it for processing.';
    public static final String DEFAULT_FINAL_INTRO  = 'Your WhatsApp submission has been processed in Salesforce.';
    public static final String DEFAULT_FINAL_FOOTER = 'This is an automated message from Salesforce. Please do not reply.';
    public static final String DEFAULT_UNAUTHORIZED = 'Access restricted: your phone number is not registered to an active @quadrobay.com Salesforce user. '
        + 'Please ask your Salesforce admin to add your WhatsApp number to your User record.';

    public static final String DEFAULT_WELCOME_TITLE  = '👋 Welcome to Quadrobay Technologies Recruitment Process';
    public static final String DEFAULT_WELCOME_BODY   = 'Hi {0}, how can I assist you today?\nPlease choose what you would like to submit:';
    public static final String DEFAULT_WELCOME_FOOTER = 'Quadrobay Recruitment · PDF, DOCX & Text';

    public static final String BTN_RESUME = 'INTAKE_RESUME';
    public static final String BTN_JD     = 'INTAKE_JD';
    public static final String BTN_TEXT   = 'INTAKE_TEXT';
    public static final String BTN_MENU   = 'INTAKE_MENU';

    private class InboundItem {
        Service__c service;
        String fileName;
        Blob fileData;
        String mediaId;
        Boolean shouldRoute;
        String replyTo;
        String replyMessage;
    }

    private class ReplyNotice {
        String toPhone;
        String body;
        ReplyNotice(String toPhone, String body) {
            this.toPhone = toPhone;
            this.body = body;
        }
    }

    private class WelcomeNotice {
        String toPhone;
        String greetingImageUrl;
        String logoUrl;
        String bodyText;
        String footerText;
        String buttonsJson;
    }

    private class InteractivePromptNotice {
        String toPhone;
        String bodyText;
        String buttonsJson;
    }

    private class CollectResult {
        List<InboundItem> items = new List<InboundItem>();
        List<ReplyNotice> unauthorizedReplies = new List<ReplyNotice>();
        List<WelcomeNotice> welcomeNotices = new List<WelcomeNotice>();
        List<InteractivePromptNotice> promptNotices = new List<InteractivePromptNotice>();
        Map<String, WhatsApp_Chat_Session__c> sessionsByDigits = new Map<String, WhatsApp_Chat_Session__c>();
    }

    @HttpGet
    global static void doGet() {
        RestResponse response = RestContext.response;
        RestRequest request = RestContext.request;
        WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
        String verifyToken = (ws != null && String.isNotBlank(ws.Verify_Token__c))
            ? ws.Verify_Token__c.trim()
            : (String.isNotBlank(System.Label.WHATSAPP_VERIFY_TOKEN)
                ? System.Label.WHATSAPP_VERIFY_TOKEN.trim()
                : 'WHATSAPPTOKEN');

        if (request.params.get('hub.verify_token') == verifyToken) {
            String challenge = request.params.get('hub.challenge');
            response.statusCode = 200;
            response.responseBody = Blob.valueOf(challenge != null ? challenge : '');
        } else {
            response.statusCode = 403;
        }
    }

    @HttpPost
    global static void doPost() {
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        String responseString = RestContext.request.requestBody != null
            ? RestContext.request.requestBody.toString()
            : '';
        if (validateWhatsAppSignature(RestContext.request) != SIGNATURE_VALID_MESSAGE) {
            response.statusCode = 401;
            response.responseBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
                'success' => false,
                'event'   => 'Unknown',
                'message' => SIGNATURE_NOT_VALID_MESSAGE
            }));
            return;
        }

        try {
            IntakeRouter.Settings cfg = IntakeRouter.getSettings();
            CollectResult collected = collectInboundItems(responseString, cfg);

            for (ReplyNotice deny : collected.unauthorizedReplies) {
                sendWhatsAppSafe(deny.body, deny.toPhone);
            }
            if (!collected.sessionsByDigits.isEmpty()) {
                Database.upsert(collected.sessionsByDigits.values(), WhatsApp_Chat_Session__c.Fields.Phone_Digits__c, false);
            }
            dispatchInteractiveReplies(collected);

            List<InboundItem> items = collected.items;
            if (items.isEmpty()) {
                respondSuccess(response);
                return;
            }

            List<Service__c> services = new List<Service__c>();
            for (InboundItem it : items) {
                services.add(it.service);
            }
            insert services;

            List<ContentVersion> versions = new List<ContentVersion>();
            Map<Integer, Integer> versionIndexByItem = new Map<Integer, Integer>();
            for (Integer i = 0; i < items.size(); i++) {
                InboundItem it = items[i];
                if (it.fileData == null) continue;
                versionIndexByItem.put(i, versions.size());
                String title = it.fileName.contains('.')
                    ? it.fileName.substringBeforeLast('.').left(255)
                    : it.fileName.left(255);
                versions.add(new ContentVersion(
                    Title                  = title,
                    PathOnClient           = it.fileName,
                    VersionData            = it.fileData,
                    FirstPublishLocationId = services[i].Id
                ));
            }
            if (!versions.isEmpty()) {
                insert versions;
                Map<Id, ContentVersion> saved = new Map<Id, ContentVersion>([
                    SELECT Id, Checksum FROM ContentVersion WHERE Id IN :versions
                ]);
                List<Service__c> checksumUpdates = new List<Service__c>();
                for (Integer i : versionIndexByItem.keySet()) {
                    Id cvId = versions[versionIndexByItem.get(i)].Id;
                    checksumUpdates.add(new Service__c(
                        Id = services[i].Id,
                        File_Checksum__c = saved.get(cvId).Checksum
                    ));
                }
                if (!checksumUpdates.isEmpty()) update checksumUpdates;
            }

            WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
            Boolean waEnabled = ws == null || ws.WhatsApp_Enabled__c != false;
            Boolean sendReceipt = ws == null || ws.Send_Receipt_Reply__c != false;
            Boolean sendFinal = ws == null || ws.Send_Final_Reply__c != false;

            List<WhatsApp_Intake_Event__e> events = new List<WhatsApp_Intake_Event__e>();
            if (cfg.enabled && waEnabled) {
                for (Integer i = 0; i < items.size(); i++) {
                    if (items[i].shouldRoute) {
                        events.add(new WhatsApp_Intake_Event__e(
                            Service_Id__c = String.valueOf(services[i].Id),
                            Media_Id__c   = items[i].mediaId,
                            File_Name__c  = items[i].fileName != null ? items[i].fileName.left(255) : null
                        ));
                    }
                }
            }
            if (!events.isEmpty()) {
                List<Database.SaveResult> pubResults = EventBus.publish(events);
                for (Database.SaveResult sr : pubResults) {
                    if (!sr.isSuccess()) {
                        String errMsg = sr.getErrors().isEmpty() ? 'Unknown Platform Event error' : sr.getErrors()[0].getMessage();
                        UtilityClass.createElog(new DmlException(errMsg), 'WhatsAppWebhook', 'publishEvent');
                    }
                }
            }

            for (InboundItem it : items) {
                if ((it.shouldRoute && !sendReceipt) || (!it.shouldRoute && !sendFinal)) continue;
                sendWhatsAppSafe(it.replyMessage, it.replyTo);
            }

            respondSuccess(response);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'WhatsAppWebhook', 'doPost');
            response.statusCode = 500;
            response.responseBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
                'success' => false,
                'event'   => 'error',
                'message' => e.getMessage()
            }));
        }
    }

    // =====================================================================
    // Inbound parsing, internal @quadrobay.com lookup & pre-DML download
    // =====================================================================

    private static CollectResult collectInboundItems(String responseString, IntakeRouter.Settings cfg) {
        CollectResult out = new CollectResult();
        if (String.isBlank(responseString)) return out;

        Map<String, Object> root = (Map<String, Object>) JSON.deserializeUntyped(responseString);
        List<Object> entries = (List<Object>) root.get('entry');
        if (entries == null || entries.isEmpty()) return out;

        List<Map<String, Object>> rawMessages = new List<Map<String, Object>>();
        List<String> rawReplyTos = new List<String>();
        List<String> rawKeys = new List<String>();
        Set<String> keysToCheck = new Set<String>();
        Set<String> phoneDigitsSet = new Set<String>();

        for (Object eObj : entries) {
            Map<String, Object> entryMap = (Map<String, Object>) eObj;
            List<Object> changes = (List<Object>) entryMap.get('changes');
            if (changes == null) continue;

            for (Object cObj : changes) {
                Map<String, Object> changeMap = (Map<String, Object>) cObj;
                Map<String, Object> valueMap = (Map<String, Object>) changeMap.get('value');
                if (valueMap == null) continue;

                List<Object> messageList = (List<Object>) valueMap.get('messages');
                if (messageList == null || messageList.isEmpty()) continue;

                List<Object> contactList = (List<Object>) valueMap.get('contacts');
                Map<String, Object> firstContact = (contactList != null && !contactList.isEmpty())
                    ? (Map<String, Object>) contactList.get(0)
                    : null;
                String waId = firstContact != null ? (String) firstContact.get('wa_id') : null;

                for (Object mObj : messageList) {
                    Map<String, Object> msgMap = (Map<String, Object>) mObj;
                    String fromPhone = firstNonBlank((String) msgMap.get('from'), (String) msgMap.get('from_x'));
                    String replyTo = firstNonBlank(fromPhone, waId);
                    String msgId = (String) msgMap.get('id');
                    String reqKey = String.isNotBlank(msgId)
                        ? ('W' + parseEmail.sha256(msgId)).left(64)
                        : null;
                    if (reqKey != null) keysToCheck.add(reqKey);

                    String digits = AiJson.digitsOnly(replyTo);
                    if (digits != null) phoneDigitsSet.add(digits);

                    rawMessages.add(msgMap);
                    rawReplyTos.add(replyTo);
                    rawKeys.add(reqKey);
                }
            }
        }

        if (rawMessages.isEmpty()) return out;

        Set<String> existingKeys = new Set<String>();
        if (!keysToCheck.isEmpty()) {
            for (Service__c existing : [
                SELECT Request_Key__c FROM Service__c WHERE Request_Key__c IN :keysToCheck
            ]) {
                existingKeys.add(existing.Request_Key__c);
            }
        }

        Map<String, User> internalUsersByDigits = findInternalUsersByPhone(phoneDigitsSet, cfg);
        Map<String, WhatsApp_Chat_Session__c> existingSessions = loadChatSessions(phoneDigitsSet);
        WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
        Boolean sendWelcomeMenu = (ws == null || ws.Send_Welcome_Menu__c != false);
        Set<String> seenInBatch = new Set<String>();
        Set<String> deniedPhonesNotified = new Set<String>();

        for (Integer i = 0; i < rawMessages.size(); i++) {
            String reqKey = rawKeys[i];
            if (reqKey != null && (existingKeys.contains(reqKey) || seenInBatch.contains(reqKey))) {
                continue;
            }
            if (reqKey != null) seenInBatch.add(reqKey);

            String replyTo = rawReplyTos[i];
            String digits = AiJson.digitsOnly(replyTo);
            User matchedUser = digits != null ? internalUsersByDigits.get(digits) : null;

            if (cfg.restrictWhatsAppToInternal && matchedUser == null) {
                if (String.isNotBlank(replyTo) && !deniedPhonesNotified.contains(replyTo)) {
                    deniedPhonesNotified.add(replyTo);
                    out.unauthorizedReplies.add(new ReplyNotice(
                        replyTo,
                        resolveWording(ws?.Unauthorized_Text__c, DEFAULT_UNAUTHORIZED)
                    ));
                }
                continue;
            }

            Map<String, Object> msgMap = rawMessages[i];
            WhatsApp_Chat_Session__c sess = digits != null
                ? (out.sessionsByDigits.containsKey(digits) ? out.sessionsByDigits.get(digits) : existingSessions.get(digits))
                : null;

            String interactiveId = extractInteractiveReplyId(msgMap);
            if (String.isNotBlank(interactiveId)) {
                handleInteractiveReply(interactiveId, replyTo, digits, matchedUser, sess, ws, out);
                continue;
            }

            Boolean hasMedia = hasInboundMedia(msgMap);
            String rawText = extractBodyText(msgMap);
            String trimmedText = rawText == null ? '' : rawText.trim();
            String activeSelection = (sess != null && sess.Expires_At__c != null && sess.Expires_At__c > Datetime.now())
                ? sess.Selected_Type__c
                : null;

            if (!hasMedia && sendWelcomeMenu && shouldShowWelcomeMenu(trimmedText, activeSelection, cfg)) {
                if (String.isNotBlank(activeSelection) && !isMenuKeyword(trimmedText)) {
                    out.promptNotices.add(buildPromptNotice(
                        replyTo,
                        activeReminderText(activeSelection, cfg.minBodyLength),
                        menuSwitchButtonsJson()
                    ));
                } else {
                    Boolean includeGreetingImg = shouldIncludeGreetingImage(ws);
                    out.welcomeNotices.add(buildWelcomeNotice(replyTo, matchedUser, ws, includeGreetingImg));
                    if (digits != null) {
                        out.sessionsByDigits.put(digits, updatedSession(sess, digits, null, null, Datetime.now()));
                    }
                }
                continue;
            }

            String explicitRequestedType = (activeSelection == IntakeController.TYPE_RESUME || activeSelection == IntakeController.TYPE_JD)
                ? activeSelection
                : null;
            InboundItem item = buildInboundItem(msgMap, replyTo, reqKey, matchedUser, explicitRequestedType, cfg);
            if (item != null) {
                out.items.add(item);
                if (digits != null && String.isNotBlank(activeSelection)) {
                    out.sessionsByDigits.put(digits, updatedSession(
                        sess, digits, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                    ));
                }
            }
        }

        return out;
    }

    /**
     * Finds active Salesforce Users whose Email domain is in Acknowledgement_Domains__c
     * (defaulting to quadrobay.com) and whose Phone or MobilePhone matches the last 10 digits.
     */
    @TestVisible
    private static Map<String, User> findInternalUsersByPhone(Set<String> targetDigits, IntakeRouter.Settings cfg) {
        Map<String, User> byDigits = new Map<String, User>();
        if (targetDigits == null || targetDigits.isEmpty()) return byDigits;

        Set<String> allowedDomains = new Set<String>();
        if (cfg != null && cfg.acknowledgementDomains != null && !cfg.acknowledgementDomains.isEmpty()) {
            allowedDomains.addAll(cfg.acknowledgementDomains);
        } else {
            allowedDomains.add(DEFAULT_INTERNAL_DOMAIN);
        }

        for (User u : [
            SELECT Id, Name, FirstName, Email, Phone, MobilePhone
            FROM User
            WHERE IsActive = true
              AND Email != null
              AND (Phone != null OR MobilePhone != null)
            LIMIT 2000
        ]) {
            String domain = u.Email.contains('@')
                ? u.Email.substringAfterLast('@').trim().toLowerCase()
                : '';
            if (!allowedDomains.contains(domain)) continue;

            String pDigits = AiJson.digitsOnly(u.Phone);
            String mDigits = AiJson.digitsOnly(u.MobilePhone);
            if (pDigits != null && targetDigits.contains(pDigits) && !byDigits.containsKey(pDigits)) {
                byDigits.put(pDigits, u);
            }
            if (mDigits != null && targetDigits.contains(mDigits) && !byDigits.containsKey(mDigits)) {
                byDigits.put(mDigits, u);
            }
        }
        return byDigits;
    }

    private static InboundItem buildInboundItem(
        Map<String, Object> msgMap,
        String replyTo,
        String reqKey,
        User matchedUser,
        String requestedType,
        IntakeRouter.Settings cfg
    ) {
        Map<String, Object> imageMap = (Map<String, Object>) msgMap.get('image');
        Map<String, Object> docMap   = (Map<String, Object>) msgMap.get('document');
        String bodyText = extractBodyText(msgMap);

        InboundItem item = new InboundItem();
        item.replyTo = replyTo;
        item.shouldRoute = false;

        Service__c serv = new Service__c(
            Source_Channel__c = CHANNEL,
            Whatsapp__c       = false,
            Request_Key__c    = reqKey,
            Requested_Type__c = requestedType,
            Retry_Count__c    = 0,
            whatsappfrom__c   = String.isNotBlank(replyTo) ? replyTo.left(20) : null,
            Email_Body__c     = bodyText != null ? bodyText.left(131000) : ''
        );
        if (matchedUser != null) {
            serv.OwnerId = matchedUser.Id;
            serv.emailfrom__c = matchedUser.Email != null ? matchedUser.Email.left(80) : null;
        }

        String senderLabel = String.isNotBlank(replyTo) ? replyTo : 'unknown sender';

        if (docMap != null && String.isNotBlank((String) docMap.get('id'))) {
            String mime = (String) docMap.get('mime_type');
            String docFilename = (String) docMap.get('filename');
            String ext = parseEmail.extensionOf(docFilename, mime);
            String displayName = String.isNotBlank(docFilename)
                ? docFilename.trim()
                : ('WhatsAppDocument' + (ext == '' ? '' : '.' + ext));
            if (!displayName.contains('.') && ext != '') displayName += '.' + ext;

            if (cfg.allowedExtensions.contains(ext)) {
                // Hand off media download to async Queueable (12 MB limit) via WhatsApp_Intake_Event__e
                item.mediaId = (String) docMap.get('id');
                item.fileName = displayName;
                item.shouldRoute = true;
                serv.Name = displayName.left(80);
                serv.Status__c = IntakeRouter.STATUS_NEW;
                serv.Status_Message__c = ('Received by WhatsApp from ' + senderLabel
                    + '. Waiting to download and identify whether it is a resume or a job description.').left(32000);
                item.replyMessage = formatWording(
                    WhatsAppUtils.getSetting()?.Receipt_Document_Text__c,
                    DEFAULT_RECEIPT_DOC,
                    displayName
                );
            } else {
                String rejectMsg = ext == 'doc'
                    ? '"' + displayName + '" is in the old Word format (.doc), which cannot be read. '
                      + 'Please save it as PDF or DOCX and send it again. Nothing was created.'
                    : '"' + displayName + '" is not a supported file type. Please send resumes and '
                      + 'job descriptions as ' + String.join(new List<String>(cfg.allowedExtensions), ' or ').toUpperCase()
                      + '. Nothing was created.';
                serv.Name = displayName.left(80);
                serv.Status__c = 'Rejected';
                serv.Detected_Type__c = 'Other';
                serv.Acknowledged__c = true;
                serv.Status_Message__c = rejectMsg.left(32000);
                item.replyMessage = buildFinalSummary(serv, null);
            }
        } else if (imageMap != null && String.isNotBlank((String) imageMap.get('id'))) {
            String rejectMsg = 'Images are not supported. Please send resumes and job descriptions as '
                + String.join(new List<String>(cfg.allowedExtensions), ' or ').toUpperCase()
                + '. Nothing was created.';
            serv.Name = firstNonBlank(replyTo, 'WhatsApp Image').left(80);
            serv.Status__c = 'Rejected';
            serv.Detected_Type__c = 'Other';
            serv.Acknowledged__c = true;
            serv.Status_Message__c = rejectMsg;
            item.replyMessage = buildFinalSummary(serv, null);
        } else {
            String trimmed = bodyText == null ? '' : bodyText.trim();
            if (trimmed.length() >= cfg.minBodyLength) {
                String baseName = 'WhatsApp - ' + senderLabel;
                Blob pdf = parseEmail.bodyAsPdf(baseName, trimmed);
                item.fileData = pdf != null ? pdf : Blob.valueOf(trimmed);
                item.fileName = pdf != null ? 'WhatsAppMessage.pdf' : 'WhatsAppMessage.txt';
                item.shouldRoute = true;
                serv.Name = item.fileName.left(80);
                serv.Status__c = IntakeRouter.STATUS_NEW;
                serv.Status_Message__c = ('Received by WhatsApp from ' + senderLabel
                    + '. Waiting to identify whether it is a resume or a job description.').left(32000);
                item.replyMessage = resolveWording(
                    WhatsAppUtils.getSetting()?.Receipt_Message_Text__c,
                    DEFAULT_RECEIPT_MSG
                );
            } else {
                String rejectMsg = 'No resume or job description was found: the message has no PDF or DOCX '
                    + 'attachment and its text is too short to be a job description or a resume. '
                    + 'Please send a PDF/DOCX file or paste the full text (at least ' + cfg.minBodyLength
                    + ' characters). Nothing was created.';
                serv.Name = firstNonBlank(replyTo, 'WhatsApp Message').left(80);
                serv.Status__c = 'Rejected';
                serv.Detected_Type__c = 'Other';
                serv.Acknowledged__c = true;
                serv.Status_Message__c = rejectMsg.left(32000);
                item.replyMessage = buildFinalSummary(serv, null);
            }
        }

        item.service = serv;
        return item;
    }

    // =====================================================================
    // Final WhatsApp summary notification (called from ServiceIntakeTrigger)
    // =====================================================================

    /**
     * Trigger entry: notifies the WhatsApp sender once processing finishes
     * (Completed, Duplicate, Rejected, or permanently Failed after retries). Never throws.
     */
    public static void onServiceAfterUpdate(List<Service__c> newList, Map<Id, Service__c> oldMap) {
        try {
            if (newList == null || newList.isEmpty()) return;
            IntakeRouter.Settings cfg = IntakeRouter.getSettings();
            Set<Id> notifyIds = new Set<Id>();

            for (Service__c s : newList) {
                if (s.Source_Channel__c != CHANNEL || s.Acknowledged__c == true
                        || String.isBlank(s.whatsappfrom__c)) {
                    continue;
                }
                Service__c old = oldMap == null ? null : oldMap.get(s.Id);
                Boolean becameFinal = IntakeRouter.FINAL_STATUSES.contains(s.Status__c)
                    && (old == null || old.Status__c != s.Status__c);
                if (!becameFinal) continue;

                // Wait to notify on Failed until automatic retries are exhausted
                Decimal tries = s.Retry_Count__c == null ? 0 : s.Retry_Count__c;
                if (s.Status__c == 'Failed' && cfg.retryChannels.contains(CHANNEL) && tries < cfg.maxRetries) {
                    continue;
                }
                notifyIds.add(s.Id);
            }

            if (notifyIds.isEmpty()) return;
            WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
            if (ws != null && ws.Send_Final_Reply__c == false) return;

            List<Service__c> toMark = new List<Service__c>();
            String baseUrl = System.Url.getOrgDomainUrl().toExternalForm();

            for (Service__c s : [
                SELECT Id, Name, Status__c, Status_Message__c, Detected_Type__c, whatsappfrom__c,
                       Account__c, Account__r.Name, Opportunity__c, Opportunity__r.Name,
                       Job_Description__c, Job_Description__r.Name
                FROM Service__c
                WHERE Id IN :notifyIds
            ]) {
                toMark.add(new Service__c(Id = s.Id, Acknowledged__c = true));
                sendWhatsAppSafe(buildFinalSummary(s, baseUrl), s.whatsappfrom__c);
            }

            if (!toMark.isEmpty()) Database.update(toMark, false);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'WhatsAppWebhook', 'onServiceAfterUpdate');
        }
    }

    @TestVisible
    private static String forWhatsAppSender(String message) {
        if (message == null) return null;
        return message
            .replaceAll('\\s*Please upload it as an? [A-Za-z ]+, or choose Auto-detect\\.', '')
            .replace('upload again', 'send it again')
            .replace('upload the file again', 'send the file again')
            .replace('Please try again.', 'It will be checked by the team.');
    }

    @TestVisible
    private static String buildFinalSummary(Service__c s, String baseUrl) {
        WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
        String intro = resolveWording(ws?.Final_Intro_Text__c, DEFAULT_FINAL_INTRO);
        String footer = resolveWording(ws?.Final_Footer_Text__c, DEFAULT_FINAL_FOOTER);
        Boolean isCompleted = (s.Status__c == 'Completed');
        Boolean isDuplicate = (s.Status__c == 'Duplicate');
        Boolean hasCandLink = (s.Account__c != null && s.Detected_Type__c == IntakeController.TYPE_RESUME);
        Boolean hasOppLink = (s.Opportunity__c != null);

        List<String> lines = new List<String>{ intro, '' };

        if (!isCompleted && String.isNotBlank(s.Status_Message__c)) {
            lines.add(forWhatsAppSender(s.Status_Message__c).left(500));
            if (isDuplicate && (hasCandLink || hasOppLink)) {
                lines.add('');
            }
        } else if (isCompleted && !hasCandLink && !hasOppLink && String.isNotBlank(s.Status_Message__c)) {
            lines.add(forWhatsAppSender(s.Status_Message__c).left(500));
        }

        String completedPrefix = isCompleted ? 'Created ' : '';
        if (hasCandLink) {
            lines.add(completedPrefix + 'Candidate: ' + s.Account__r.Name + ' - ' + baseUrl + '/' + s.Account__c);
        }
        if (hasOppLink) {
            lines.add(completedPrefix + 'Job Description: ' + s.Opportunity__r.Name + ' - ' + baseUrl + '/' + s.Opportunity__c);
        }
        lines.add('');
        lines.add(footer);
        return String.join(lines, '\n');
    }

    /** Sample WhatsApp messages built from saved wording settings for the WhatsApp Configuration preview. */
    public static Map<String, String> previewReplies() {
        String baseUrl = System.Url.getOrgDomainUrl().toExternalForm();
        String receipt = formatWording(WhatsAppUtils.getSetting()?.Receipt_Document_Text__c, DEFAULT_RECEIPT_DOC, 'Priya_Resume.pdf');

        Service__c okSvc = new Service__c(
            Name = 'Priya_Resume.pdf',
            Status__c = 'Completed',
            Detected_Type__c = IntakeController.TYPE_RESUME,
            Status_Message__c = 'Created candidate Priya Sharma.',
            Account__c = '001000000000001AAA',
            Account__r = new Account(Name = 'Priya Sharma')
        );
        Service__c dupSvc = new Service__c(
            Name = 'Priya_Resume.pdf',
            Status__c = 'Duplicate',
            Detected_Type__c = IntakeController.TYPE_RESUME,
            Status_Message__c = 'This exact file was already uploaded on 30 Nov 2026 11:30. No new records were created.',
            Account__c = '001000000000001AAA',
            Account__r = new Account(Name = 'Priya Sharma')
        );
        Service__c rejSvc = new Service__c(
            Name = 'scan_photo.png',
            Status__c = 'Rejected',
            Detected_Type__c = 'Other',
            Status_Message__c = 'Images are not supported. Please send resumes and job descriptions as PDF or DOCX. Nothing was created.'
        );
        String titleText = resolveWording(WhatsAppUtils.getSetting()?.Welcome_Title_Text__c, DEFAULT_WELCOME_TITLE);
        String bodyPrompt = resolveWording(WhatsAppUtils.getSetting()?.Welcome_Body_Text__c, DEFAULT_WELCOME_BODY)
            .replace('{0}', 'Priya');
        return new Map<String, String>{
            'welcomeTitle' => titleText,
            'welcomeBody' => bodyPrompt,
            'welcomeFooter' => DEFAULT_WELCOME_FOOTER,
            'welcomeLogoUrl' => resolveWelcomeLogoUrl(WhatsAppUtils.getSetting()),
            'welcomeGreetingUrl' => resolveWelcomeGreetingUrl(WhatsAppUtils.getSetting()),
            'receipt' => receipt,
            'ok' => buildFinalSummary(okSvc, baseUrl),
            'duplicate' => buildFinalSummary(dupSvc, baseUrl),
            'rejected' => buildFinalSummary(rejSvc, baseUrl)
        };
    }

    // =====================================================================
    // Interactive Welcome Menu & Chat Session helpers
    // =====================================================================

    private static Map<String, WhatsApp_Chat_Session__c> loadChatSessions(Set<String> phoneDigits) {
        Map<String, WhatsApp_Chat_Session__c> byPhone = new Map<String, WhatsApp_Chat_Session__c>();
        if (phoneDigits == null || phoneDigits.isEmpty()) return byPhone;
        for (WhatsApp_Chat_Session__c cs : [
            SELECT Id, Phone_Digits__c, Selected_Type__c, Expires_At__c, Last_Welcomed_At__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c IN :phoneDigits
        ]) {
            byPhone.put(cs.Phone_Digits__c, cs);
        }
        return byPhone;
    }

    private static WhatsApp_Chat_Session__c updatedSession(
        WhatsApp_Chat_Session__c existing,
        String digits,
        String selectedType,
        Datetime expiresAt,
        Datetime lastWelcomedAt
    ) {
        WhatsApp_Chat_Session__c cs = existing != null
            ? existing.clone(true, true, false, false)
            : new WhatsApp_Chat_Session__c(Phone_Digits__c = digits);
        cs.Phone_Digits__c = digits;
        cs.Selected_Type__c = selectedType;
        cs.Expires_At__c = expiresAt;
        cs.Last_Welcomed_At__c = lastWelcomedAt;
        return cs;
    }

    private static String extractInteractiveReplyId(Map<String, Object> msgMap) {
        if (msgMap == null) return null;
        Map<String, Object> interactive = (Map<String, Object>) msgMap.get('interactive');
        if (interactive == null) return null;
        Map<String, Object> btn = (Map<String, Object>) interactive.get('button_reply');
        if (btn != null && String.isNotBlank((String) btn.get('id'))) return ((String) btn.get('id')).trim();
        Map<String, Object> lst = (Map<String, Object>) interactive.get('list_reply');
        if (lst != null && String.isNotBlank((String) lst.get('id'))) return ((String) lst.get('id')).trim();
        return null;
    }

    private static Boolean hasInboundMedia(Map<String, Object> msgMap) {
        if (msgMap == null) return false;
        Map<String, Object> docMap = (Map<String, Object>) msgMap.get('document');
        Map<String, Object> imageMap = (Map<String, Object>) msgMap.get('image');
        return (docMap != null && String.isNotBlank((String) docMap.get('id')))
            || (imageMap != null && String.isNotBlank((String) imageMap.get('id')));
    }

    private static String extractBodyText(Map<String, Object> msgMap) {
        if (msgMap == null) return null;
        Map<String, Object> textMap = (Map<String, Object>) msgMap.get('text');
        Map<String, Object> imageMap = (Map<String, Object>) msgMap.get('image');
        Map<String, Object> docMap = (Map<String, Object>) msgMap.get('document');
        String bodyText = textMap != null ? (String) textMap.get('body') : null;
        if (String.isBlank(bodyText) && imageMap != null) bodyText = (String) imageMap.get('caption');
        if (String.isBlank(bodyText) && docMap != null) bodyText = (String) docMap.get('caption');
        return bodyText;
    }

    private static Boolean isMenuKeyword(String trimmedText) {
        if (String.isBlank(trimmedText)) return true;
        String lower = trimmedText.toLowerCase().trim();
        return lower == 'hi' || lower == 'hello' || lower == 'hey' || lower == 'menu'
            || lower == 'start' || lower == 'help' || lower == 'namaste'
            || lower == 'restart' || lower == 'reset' || lower == 'options' || lower == '?';
    }

    private static Boolean shouldShowWelcomeMenu(String trimmedText, String activeSelection, IntakeRouter.Settings cfg) {
        if (isMenuKeyword(trimmedText)) return true;
        return String.isBlank(trimmedText) || trimmedText.length() < cfg.minBodyLength;
    }

    private static Boolean shouldIncludeGreetingImage(WhatsApp_Setting__mdt ws) {
        return ws == null || ws.Send_Welcome_Image__c != false;
    }

    private static void handleInteractiveReply(
        String replyId,
        String replyTo,
        String digits,
        User matchedUser,
        WhatsApp_Chat_Session__c sess,
        WhatsApp_Setting__mdt ws,
        CollectResult out
    ) {
        if (replyId == BTN_MENU) {
            out.welcomeNotices.add(buildWelcomeNotice(replyTo, matchedUser, ws, false));
            if (digits != null) {
                out.sessionsByDigits.put(digits, updatedSession(sess, digits, null, null, Datetime.now()));
            }
            return;
        }
        String selection = null;
        String guidance = null;
        if (replyId == BTN_RESUME) {
            selection = IntakeController.TYPE_RESUME;
            guidance = '📄 *Resume selected*\nPlease attach and send the candidate\'s Resume (PDF or DOCX), or paste the full resume text.';
        } else if (replyId == BTN_JD) {
            selection = IntakeController.TYPE_JD;
            guidance = '💼 *Job Description selected*\nPlease attach and send the Job Description (PDF or DOCX), or paste the full JD text.';
        } else if (replyId == BTN_TEXT) {
            selection = 'Content Text';
            guidance = '📝 *Content Text selected*\nPlease paste the full Resume or Job Description text here (at least '
                + IntakeRouter.getSettings().minBodyLength + ' characters) and I will detect and process it automatically.';
        } else {
            out.welcomeNotices.add(buildWelcomeNotice(replyTo, matchedUser, ws, false));
            return;
        }
        if (digits != null) {
            out.sessionsByDigits.put(digits, updatedSession(
                sess, digits, selection, Datetime.now().addMinutes(30),
                sess != null ? sess.Last_Welcomed_At__c : null
            ));
        }
        out.promptNotices.add(buildPromptNotice(replyTo, guidance, menuSwitchButtonsJson()));
    }

    private static String activeReminderText(String selection, Integer minLen) {
        if (selection == 'Content Text') {
            return 'Please paste the full Resume or Job Description text (at least ' + minLen
                + ' characters), or tap *Change Option* below.';
        }
        return 'You selected *' + selection + '*. Please send a PDF/DOCX attachment (or paste the full text at least '
            + minLen + ' characters), or tap *Change Option* below.';
    }

    private static WelcomeNotice buildWelcomeNotice(String toPhone, User matchedUser, WhatsApp_Setting__mdt ws, Boolean includeGreetingImg) {
        WelcomeNotice wn = new WelcomeNotice();
        wn.toPhone = toPhone;
        String senderName = (matchedUser != null && String.isNotBlank(matchedUser.FirstName))
            ? matchedUser.FirstName
            : ((matchedUser != null && String.isNotBlank(matchedUser.Name)) ? matchedUser.Name : 'there');
        String title = resolveWording(ws?.Welcome_Title_Text__c, DEFAULT_WELCOME_TITLE);
        String bodyPrompt = resolveWording(ws?.Welcome_Body_Text__c, DEFAULT_WELCOME_BODY).replace('{0}', senderName);
        wn.bodyText = '*' + title + '*\n\n' + bodyPrompt;
        wn.footerText = DEFAULT_WELCOME_FOOTER;
        wn.logoUrl = resolveWelcomeLogoUrl(ws);
        wn.greetingImageUrl = includeGreetingImg ? resolveWelcomeGreetingUrl(ws) : null;
        wn.buttonsJson = welcomeButtonsJson();
        return wn;
    }

    private static InteractivePromptNotice buildPromptNotice(String toPhone, String bodyText, String buttonsJson) {
        InteractivePromptNotice pn = new InteractivePromptNotice();
        pn.toPhone = toPhone;
        pn.bodyText = bodyText;
        pn.buttonsJson = buttonsJson;
        return pn;
    }

    private static String resolveWelcomeLogoUrl(WhatsApp_Setting__mdt ws) {
        return (ws != null && String.isNotBlank(ws.Welcome_Logo_Url__c))
            ? ws.Welcome_Logo_Url__c.trim()
            : WhatsAppUtils.resolveStaticResourceUrl('QBFullLogo');
    }

    private static String resolveWelcomeGreetingUrl(WhatsApp_Setting__mdt ws) {
        return (ws != null && String.isNotBlank(ws.Welcome_Greeting_Image_Url__c))
            ? ws.Welcome_Greeting_Image_Url__c.trim()
            : WhatsAppUtils.resolveStaticResourceUrl('QuadrobayWelcomeSticker');
    }

    private static String welcomeButtonsJson() {
        return JSON.serialize(new List<Map<String, String>>{
            new Map<String, String>{ 'id' => BTN_RESUME, 'title' => 'Resume' },
            new Map<String, String>{ 'id' => BTN_JD, 'title' => 'Job Description' },
            new Map<String, String>{ 'id' => BTN_TEXT, 'title' => 'Content Text' }
        });
    }

    private static String menuSwitchButtonsJson() {
        return JSON.serialize(new List<Map<String, String>>{
            new Map<String, String>{ 'id' => BTN_MENU, 'title' => 'Change Option' }
        });
    }

    private static void dispatchInteractiveReplies(CollectResult collected) {
        if (System.isFuture() || System.isBatch()) return;
        for (WelcomeNotice wn : collected.welcomeNotices) {
            if (String.isBlank(wn.toPhone) || Limits.getFutureCalls() >= Limits.getLimitFutureCalls()) break;
            WhatsAppUtils.sendWelcomeSequence(wn.greetingImageUrl, wn.logoUrl, wn.bodyText, wn.footerText, wn.buttonsJson, wn.toPhone);
        }
        for (InteractivePromptNotice pn : collected.promptNotices) {
            if (String.isBlank(pn.toPhone) || Limits.getFutureCalls() >= Limits.getLimitFutureCalls()) break;
            WhatsAppUtils.sendInteractivePrompt(pn.bodyText, pn.buttonsJson, pn.toPhone);
        }
    }

    private static String resolveWording(String customVal, String builtIn) {
        WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
        return (ws != null && ws.Use_Custom_Wording__c == true && String.isNotBlank(customVal))
            ? customVal.trim()
            : builtIn;
    }

    private static String formatWording(String customVal, String builtIn, String arg0) {
        String tpl = resolveWording(customVal, builtIn);
        return tpl.replace('{0}', arg0 == null ? '' : arg0);
    }

    // =====================================================================
    // Helpers & signature validation
    // =====================================================================

    private static void sendWhatsAppSafe(String message, String toPhone) {
        if (String.isBlank(message) || String.isBlank(toPhone)) return;
        if (System.isFuture() || System.isBatch() || Limits.getFutureCalls() >= Limits.getLimitFutureCalls()) {
            return;
        }
        WhatsAppUtils.sendTextMessage(message, toPhone);
    }

    private static void respondSuccess(RestResponse response) {
        response.statusCode = 200;
        response.responseBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
            'success' => true,
            'event'   => 'success'
        }));
    }

    private static String firstNonBlank(String a, String b) {
        return String.isNotBlank(a) ? a : (String.isNotBlank(b) ? b : null);
    }

    private static String getHeaderIgnoreCase(Map<String, String> headers, String targetKey) {
        if (headers == null || String.isBlank(targetKey)) return null;
        if (headers.containsKey(targetKey)) return headers.get(targetKey);
        for (String key : headers.keySet()) {
            if (key != null && key.equalsIgnoreCase(targetKey)) {
                return headers.get(key);
            }
        }
        return null;
    }

    private static String validateWhatsAppSignature(RestRequest request) {
        if (request == null || request.requestBody == null) {
            return SIGNATURE_NOT_VALID_MESSAGE;
        }
        String whatsAppSignature = getHeaderIgnoreCase(request.headers, 'X-Hub-Signature-256');
        WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
        String whatsAppSecret = (ws != null && String.isNotBlank(ws.App_Secret__c))
            ? ws.App_Secret__c.trim()
            : System.Label.WHATSAPPSECRET;
        if (String.isBlank(whatsAppSignature) || String.isBlank(whatsAppSecret)) {
            return SIGNATURE_NOT_VALID_MESSAGE;
        }

        Blob signedPayload = Crypto.generateMac('hmacSHA256', request.requestBody, Blob.valueOf(whatsAppSecret.trim()));
        String encodedPayload = 'sha256=' + EncodingUtil.convertToHex(signedPayload);
        return encodedPayload.equalsIgnoreCase(whatsAppSignature.trim())
            ? SIGNATURE_VALID_MESSAGE
            : SIGNATURE_NOT_VALID_MESSAGE;
    }
}