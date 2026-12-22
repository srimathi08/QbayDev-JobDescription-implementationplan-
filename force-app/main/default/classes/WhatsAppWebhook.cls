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
 *   - GET: verification challenge using WhatsAppUtils.resolveVerifyToken() (from WhatsApp_Credential__c)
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

    public static final String DEFAULT_RECEIPT_DOC  = 'Got it, thanks! I received *{0}* and am reading through it now...';
    public static final String DEFAULT_RECEIPT_MSG  = 'Got it, thanks! I received your message and am processing it now...';
    public static final String DEFAULT_FINAL_INTRO  = 'All set — your submission is now in Salesforce.';
    public static final String DEFAULT_FINAL_FOOTER = 'Thanks! Send another resume or job description anytime.';
    public static final String DEFAULT_UNAUTHORIZED = 'Access restricted: your phone number is not registered to an active @quadrobay.com Salesforce user. '
        + 'Please ask your Salesforce admin to add your WhatsApp number to your User record.';

    public static final String DEFAULT_WELCOME_TITLE  = '👋 Welcome to Quadrobay Technologies Recruitment Process';
    public static final String DEFAULT_WELCOME_BODY   = 'Hi {0}, how can I assist you today?\nPlease choose what you would like to submit:';

    public static final String BTN_RESUME      = 'INTAKE_RESUME';
    public static final String BTN_JD          = 'INTAKE_JD';
    public static final String BTN_TEXT        = 'INTAKE_TEXT';
    public static final String BTN_MENU        = 'INTAKE_MENU';
    public static final String BTN_CANCEL      = 'INTAKE_CANCEL';
    public static final String BTN_DONE        = 'INTAKE_DONE';
    public static final String BTN_JD_EXISTING    = 'INTAKE_JD_EXISTING';
    public static final String BTN_JD_NEW         = 'INTAKE_JD_NEW';
    public static final String BTN_CONFIRM_DELETE = 'INTAKE_CONFIRM_DELETE';
    public static final String BTN_VOICE_CONFIRM  = 'INTAKE_VOICE_CONFIRM';

    public static final String STEP_CONTACT         = 'AWAITING_CONTACT';
    public static final String STEP_COMPANY         = 'AWAITING_COMPANY';
    public static final String STEP_JD_DECISION     = 'AWAITING_JD_DECISION';
    public static final String STEP_MISSING_DETAILS = 'AWAITING_MISSING_DETAILS';
    public static final String STEP_CONFIRM_DELETE  = 'AWAITING_CONFIRM_DELETE';
    public static final String STEP_VOICE_CONFIRM   = 'AWAITING_VOICE_CONFIRM';

    public static final String TPL_WELCOME_TITLE         = 'WELCOME_TITLE';
    public static final String TPL_WELCOME_BODY          = 'WELCOME_BODY';
    public static final String TPL_RECEIPT_DOC           = 'RECEIPT_DOC';
    public static final String TPL_RECEIPT_MSG           = 'RECEIPT_MSG';
    public static final String TPL_FINAL_INTRO           = 'FINAL_INTRO';
    public static final String TPL_FINAL_FOOTER          = 'FINAL_FOOTER';
    public static final String TPL_UNAUTHORIZED          = 'UNAUTHORIZED';
    public static final String TPL_MISSING_CONTACT       = 'MISSING_CONTACT_PROMPT';
    public static final String TPL_MISSING_FIELDS        = 'MISSING_FIELDS_PROMPT';
    public static final String TPL_CANDIDATE_UPDATED     = 'CANDIDATE_UPDATED_OK';
    public static final String TPL_CLOSING_REPLY         = 'CLOSING_REPLY';
    public static final String TPL_MISSING_COMPANY       = 'MISSING_COMPANY_PROMPT';
    public static final String TPL_JD_DECISION           = 'JD_DUPLICATE_PROMPT';
    public static final String TPL_TYPE_MISMATCH_RESUME  = 'TYPE_MISMATCH_RESUME';
    public static final String TPL_TYPE_MISMATCH_JD      = 'TYPE_MISMATCH_JD';
    public static final String TPL_CONTENT_TEXT_NO_FILES = 'CONTENT_TEXT_NO_FILES';
    public static final String TPL_DELETE_CONFIRM        = 'DELETE_CONFIRM_PROMPT';
    public static final String TPL_DELETE_CONFIRMED      = 'DELETE_CONFIRMED_OK';
    public static final String TPL_DELETE_NOT_FOUND      = 'DELETE_NOT_FOUND';
    public static final String TPL_INVALID_LINKEDIN      = 'INVALID_LINKEDIN_URL';

    public static final String DEFAULT_MISSING_CONTACT = 'I found {candidateName} on the resume, but I couldn\'t spot their email, phone number, or LinkedIn.\n\nCould you reply with whichever contact details you have? Once I have at least one, I\'ll create their Candidate profile right away.';
    public static final String DEFAULT_MISSING_FIELDS  = 'Created Candidate: *{candidateName}* - {link}\n\n{askLine}\n\nOtherwise, tap *Done* (or just say *skip*) whenever you\'re all set.';
    public static final String DEFAULT_CANDIDATE_UPDATED = '{actionSummary}\n\n{completionNote}';
    public static final String DEFAULT_CLOSING_REPLY   = 'No problem at all — the profile is all set! Send another resume or job description anytime.';
    public static final String DEFAULT_MISSING_COMPANY = 'I extracted the Job Description details, though the client or company name wasn\'t mentioned.\n\nWhich *Client / Company Name* is this role for?';
    public static final String DEFAULT_JD_DECISION     = 'I found a matching Job Description already in Salesforce ({opportunityName}).\n\nWould you like me to update that one, or create a brand-new Job Description?';
    public static final String DEFAULT_TYPE_MISMATCH_RESUME = 'You selected *Resume*, but the content you sent appears to be a *Job Description* — so nothing was created in Salesforce.\n\nPlease send a candidate\'s Resume, or tap *Change Option* to switch.';
    public static final String DEFAULT_TYPE_MISMATCH_JD = 'You selected *Job Description*, but the content you sent appears to be a *Resume* — so nothing was created in Salesforce.\n\nPlease send a Job Description, or tap *Change Option* to switch.';
    public static final String DEFAULT_CONTENT_TEXT_NO_FILES = 'You selected *Content Text*, which accepts only pasted text (attachments aren\'t processed in this mode).\n\nPlease paste the Resume or Job Description text here, or tap *Change Option* to send a file.';
    public static final String DEFAULT_DELETE_CONFIRM = 'Just to make sure — do you want to permanently delete {recordLabel} from Salesforce?';
    public static final String DEFAULT_DELETE_CONFIRMED = 'Done — {recordLabel} has been deleted from Salesforce. Send another resume or job description anytime!';
    public static final String DEFAULT_DELETE_NOT_FOUND = 'I couldn\'t find a recent record created from this WhatsApp number matching that.\n\nTry sending `delete last` or include the exact name (for example: `delete Job Description : QA Testing Engineer`).';
    public static final String DEFAULT_INVALID_LINKEDIN = 'That doesn\'t look like a valid personal LinkedIn profile URL.\n\nPlease send a personal `/in/` LinkedIn link (for example: `https://www.linkedin.com/in/john-doe` or `linkedin.com/in/john-doe`). Company pages (`/company/...`) and external links aren\'t accepted.';

    @TestVisible
    static Map<String, WhatsApp_Reply_Template__c> cachedTemplatesByKey;

    public static void clearTemplateCache() {
        cachedTemplatesByKey = null;
    }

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
        List<ReplyNotice> textReplies = new List<ReplyNotice>();
        List<WelcomeNotice> welcomeNotices = new List<WelcomeNotice>();
        List<InteractivePromptNotice> promptNotices = new List<InteractivePromptNotice>();
        Map<String, WhatsApp_Chat_Session__c> sessionsByDigits = new Map<String, WhatsApp_Chat_Session__c>();
        List<WhatsApp_Intake_Event__e> followUpEvents = new List<WhatsApp_Intake_Event__e>();
    }

    @HttpGet
    global static void doGet() {
        RestResponse response = RestContext.response;
        RestRequest request = RestContext.request;
        String verifyToken = WhatsAppUtils.resolveVerifyToken();

        if (String.isNotBlank(verifyToken) && request.params.get('hub.verify_token') == verifyToken) {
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
            if (!collected.followUpEvents.isEmpty()) {
                publishIntakeEvents(collected.followUpEvents, 'publishFollowUpEvent');
            }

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
                publishIntakeEvents(events, 'publishEvent');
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
                        resolveDynamicBody(TPL_UNAUTHORIZED, ws?.Unauthorized_Text__c, DEFAULT_UNAUTHORIZED, null)
                    ));
                }
                continue;
            }

            Map<String, Object> msgMap = rawMessages[i];
            WhatsApp_Chat_Session__c sess = digits != null
                ? (out.sessionsByDigits.containsKey(digits) ? out.sessionsByDigits.get(digits) : existingSessions.get(digits))
                : null;

            String interactiveId = extractInteractiveReplyId(msgMap);
            Boolean sessionActive = (sess != null && sess.Expires_At__c != null && sess.Expires_At__c > Datetime.now());
            Id pendingServiceId = (sessionActive && String.isNotBlank(sess.Pending_Service_Id__c)) ? safeId(sess.Pending_Service_Id__c) : null;
            String pendingStep = (pendingServiceId != null) ? sess.Pending_Step__c : null;

            if (String.isNotBlank(interactiveId)) {
                handleInteractiveReply(interactiveId, replyTo, digits, matchedUser, sess, pendingServiceId, pendingStep, ws, out);
                continue;
            }

            Boolean hasMedia = hasInboundMedia(msgMap);
            Map<String, Object> audioMap = (Map<String, Object>) msgMap.get('audio');
            Boolean hasAudio = (audioMap != null && String.isNotBlank((String) audioMap.get('id')));
            String rawText = extractBodyText(msgMap);
            String trimmedText = rawText == null ? '' : rawText.trim();
            String activeSelection = sessionActive ? sess.Selected_Type__c : null;

            if (hasMedia && !hasAudio && activeSelection == 'Content Text') {
                out.promptNotices.add(buildPromptNotice(
                    replyTo,
                    resolveDynamicBody(TPL_CONTENT_TEXT_NO_FILES, null, DEFAULT_CONTENT_TEXT_NO_FILES, null),
                    resolveDynamicButtons(TPL_CONTENT_TEXT_NO_FILES, menuSwitchButtonsJson())
                ));
                continue;
            }

            if (!hasMedia && !hasAudio && pendingStep != STEP_CONFIRM_DELETE && !isMenuKeyword(trimmedText)) {
                Map<String, String> delCmd = parseDeleteCommand(trimmedText);
                if (delCmd != null) {
                    handleDeleteRequest(delCmd, replyTo, digits, sess, out);
                    continue;
                }
            }

            if (!hasMedia && !hasAudio && pendingServiceId != null && String.isNotBlank(pendingStep)) {
                Boolean menuCmd = isMenuKeyword(trimmedText);
                if (menuCmd) {
                    if (sendWelcomeMenu) {
                        out.welcomeNotices.add(buildWelcomeNotice(replyTo, matchedUser, ws, shouldIncludeGreetingImage(ws)));
                        if (digits != null) {
                            out.sessionsByDigits.put(digits, updatedSession(sess, digits, null, null, null, null, Datetime.now()));
                        }
                        continue;
                    }
                } else {
                    handlePendingFollowUp(pendingServiceId, pendingStep, trimmedText, replyTo, digits, matchedUser, sess, out);
                    continue;
                }
            }

            if (!hasMedia && String.isBlank(activeSelection) && !isMenuKeyword(trimmedText) && !isClosingReply(trimmedText)) {
                Integer maxCorrectionLen = Math.min(cfg.minBodyLength != null ? cfg.minBodyLength : 200, 200);
                if (String.isNotBlank(trimmedText) && trimmedText.length() < maxCorrectionLen && digits != null) {
                    Boolean explicitUpdate = hasExplicitUpdatePrefix(trimmedText);
                    Map<String, String> parsedContact = parseFollowUpContact(trimmedText);
                    if (String.isNotBlank(parsedContact.get('email'))
                            || String.isNotBlank(parsedContact.get('phone'))
                            || String.isNotBlank(parsedContact.get('linkedIn'))) {
                        Service__c recentCandSvc = findRecentCompletedCandidateService(digits, explicitUpdate);
                        if (recentCandSvc != null) {
                            out.followUpEvents.add(buildFollowUpEvent(recentCandSvc.Id, STEP_MISSING_DETAILS, new Map<String, Object>{
                                'email'    => parsedContact.get('email'),
                                'phone'    => parsedContact.get('phone'),
                                'linkedIn' => parsedContact.get('linkedIn'),
                                'replyTo'  => replyTo,
                                'digits'   => digits
                            }));
                            continue;
                        }
                    } else if (detectInvalidLinkedInAttempt(trimmedText)
                            && findRecentCompletedCandidateService(digits, true) != null) {
                        out.textReplies.add(new ReplyNotice(
                            replyTo,
                            resolveDynamicBody(TPL_INVALID_LINKEDIN, null, DEFAULT_INVALID_LINKEDIN, null)
                        ));
                        continue;
                    }
                }
            }

            if (!hasMedia && !hasAudio && sendWelcomeMenu && shouldShowWelcomeMenu(trimmedText, activeSelection, cfg)) {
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
                        out.sessionsByDigits.put(digits, updatedSession(sess, digits, null, null, null, null, Datetime.now()));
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
                if (digits != null && (String.isNotBlank(activeSelection) || pendingServiceId != null)) {
                    out.sessionsByDigits.put(digits, updatedSession(
                        sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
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
        Map<String, Object> audioMap = (Map<String, Object>) msgMap.get('audio');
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

        Set<String> supportedImageExts = new Set<String>{ 'jpg', 'jpeg', 'png' };

        if (docMap != null && String.isNotBlank((String) docMap.get('id'))) {
            String mime = (String) docMap.get('mime_type');
            String docFilename = (String) docMap.get('filename');
            String ext = parseEmail.extensionOf(docFilename, mime);
            String displayName = String.isNotBlank(docFilename)
                ? docFilename.trim()
                : ('WhatsAppDocument' + (ext == '' ? '' : '.' + ext));
            if (!displayName.contains('.') && ext != '') displayName += '.' + ext;

            if (cfg.allowedExtensions.contains(ext) || supportedImageExts.contains(ext)) {
                // Hand off media download to async Queueable (12 MB limit) via WhatsApp_Intake_Event__e
                item.mediaId = (String) docMap.get('id');
                item.fileName = displayName;
                item.shouldRoute = true;
                serv.Name = displayName.left(80);
                serv.Status__c = IntakeRouter.STATUS_NEW;
                serv.Status_Message__c = ('Received by WhatsApp from ' + senderLabel
                    + '. Waiting to download and identify whether it is a resume or a job description.').left(32000);
                item.replyMessage = resolveDynamicBody(
                    TPL_RECEIPT_DOC,
                    WhatsAppUtils.getSetting()?.Receipt_Document_Text__c,
                    DEFAULT_RECEIPT_DOC,
                    new Map<String, String>{ '0' => displayName, 'fileName' => displayName }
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
            String mime = (String) imageMap.get('mime_type');
            String ext = parseEmail.extensionOf(null, mime);
            if (String.isBlank(ext)) ext = 'jpg';
            if (supportedImageExts.contains(ext)) {
                String rawCaption = (String) imageMap.get('caption');
                String cleanCaption = (String.isNotBlank(rawCaption) && !rawCaption.contains('\n') && rawCaption.trim().length() <= 60)
                    ? rawCaption.trim().replaceAll('[^A-Za-z0-9._-]+', '_').replaceAll('^_+|_+$', '')
                    : null;
                String displayName = String.isNotBlank(cleanCaption)
                    ? (cleanCaption.toLowerCase().endsWith('.' + ext) ? cleanCaption : cleanCaption + '.' + ext)
                    : ('WhatsAppImage.' + ext);
                String receiptLabel = String.isNotBlank(cleanCaption) ? displayName : 'your image';
                item.mediaId = (String) imageMap.get('id');
                item.fileName = displayName;
                item.shouldRoute = true;
                serv.Name = displayName.left(80);
                serv.Status__c = IntakeRouter.STATUS_NEW;
                serv.Status_Message__c = ('Received by WhatsApp from ' + senderLabel
                    + '. Waiting to download and identify whether it is a resume or a job description.').left(32000);
                item.replyMessage = resolveDynamicBody(
                    TPL_RECEIPT_DOC,
                    WhatsAppUtils.getSetting()?.Receipt_Document_Text__c,
                    DEFAULT_RECEIPT_DOC,
                    new Map<String, String>{ '0' => receiptLabel, 'fileName' => receiptLabel }
                ).replace('*your image*', 'your image');
            } else {
                String rejectMsg = 'This image format is not supported. Please send resumes and job descriptions as '
                    + String.join(new List<String>(cfg.allowedExtensions), ' or ').toUpperCase()
                    + ' or JPG/PNG. Nothing was created.';
                serv.Name = firstNonBlank(replyTo, 'WhatsApp Image').left(80);
                serv.Status__c = 'Rejected';
                serv.Detected_Type__c = 'Other';
                serv.Acknowledged__c = true;
                serv.Status_Message__c = rejectMsg;
                item.replyMessage = buildFinalSummary(serv, null);
            }
        } else if (audioMap != null && String.isNotBlank((String) audioMap.get('id'))) {
            String mime = (String) audioMap.get('mime_type');
            String ext = parseEmail.extensionOf(null, mime);
            if (String.isBlank(ext) || ext.contains('ogg')) ext = 'ogg';
            String displayName = 'WhatsAppVoice.' + ext;
            item.mediaId = (String) audioMap.get('id');
            item.fileName = displayName;
            item.shouldRoute = true;
            serv.Name = displayName.left(80);
            serv.Status__c = IntakeRouter.STATUS_NEW;
            serv.Status_Message__c = ('Received WhatsApp voice note from ' + senderLabel
                + '. Waiting to transcribe and process.').left(32000);
            item.replyMessage = 'Got it! Listening to your voice note now...';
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
                item.replyMessage = resolveDynamicBody(
                    TPL_RECEIPT_MSG,
                    WhatsAppUtils.getSetting()?.Receipt_Message_Text__c,
                    DEFAULT_RECEIPT_MSG,
                    null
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
            Set<Id> reviewIds = new Set<Id>();

            for (Service__c s : newList) {
                if (s.Source_Channel__c != CHANNEL || String.isBlank(s.whatsappfrom__c)) continue;
                Service__c old = oldMap == null ? null : oldMap.get(s.Id);
                Boolean statusChanged = (old == null || old.Status__c != s.Status__c);
                if (!statusChanged) continue;

                if (s.Status__c == IntakeProcessor.STATUS_NEEDS_REVIEW && s.Acknowledged__c != true) {
                    reviewIds.add(s.Id);
                    continue;
                }
                if (s.Acknowledged__c == true || !IntakeRouter.FINAL_STATUSES.contains(s.Status__c)) continue;

                Decimal tries = s.Retry_Count__c == null ? 0 : s.Retry_Count__c;
                if (s.Status__c == 'Failed' && cfg.retryChannels.contains(CHANNEL) && tries < cfg.maxRetries) {
                    continue;
                }
                notifyIds.add(s.Id);
            }

            Set<Id> allIds = new Set<Id>(notifyIds);
            allIds.addAll(reviewIds);
            if (allIds.isEmpty()) return;

            WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
            Boolean sendFinal = (ws == null || ws.Send_Final_Reply__c != false);

            List<Service__c> queried = [
                SELECT Id, Name, Status__c, Status_Message__c, Requested_Type__c, Detected_Type__c, whatsappfrom__c, AI_Response__c,
                       Account__c, Account__r.Name, Account__r.Personal_Email__c, Account__r.Phone, Account__r.LinkedIn__c,
                       Opportunity__c, Opportunity__r.Name, Job_Description__c, Job_Description__r.Name
                FROM Service__c
                WHERE Id IN :allIds
            ];

            Set<String> phoneDigits = new Set<String>();
            for (Service__c s : queried) {
                String d = AiJson.digitsOnly(s.whatsappfrom__c);
                if (d != null) phoneDigits.add(d);
            }
            Map<String, WhatsApp_Chat_Session__c> sessionsByDigits = loadChatSessions(phoneDigits);
            Map<String, WhatsApp_Chat_Session__c> sessionUpdates = new Map<String, WhatsApp_Chat_Session__c>();
            List<Service__c> toMark = new List<Service__c>();
            String baseUrl = System.Url.getOrgDomainUrl().toExternalForm();

            for (Service__c s : queried) {
                String digits = AiJson.digitsOnly(s.whatsappfrom__c);
                WhatsApp_Chat_Session__c sess = digits != null ? sessionsByDigits.get(digits) : null;

                if (reviewIds.contains(s.Id)) {
                    String step = reviewStepFor(s);
                    if (digits != null && step != null) {
                        sessionUpdates.put(digits, updatedSession(
                            sess, digits, null, String.valueOf(s.Id), step,
                            Datetime.now().addHours(2), sess != null ? sess.Last_Welcomed_At__c : null
                        ));
                    }
                    if (sendFinal) sendReviewPrompt(s, step);
                    continue;
                }

                toMark.add(new Service__c(Id = s.Id, Acknowledged__c = true));

                List<String> missingFields = (s.Status__c == 'Completed'
                    && s.Detected_Type__c == IntakeController.TYPE_RESUME
                    && s.Account__c != null
                    && digits != null)
                    ? missingCandidateFields(s.Account__r)
                    : new List<String>();

                if (!missingFields.isEmpty()) {
                    sessionUpdates.put(digits, updatedSession(
                        sess, digits, null, String.valueOf(s.Id), STEP_MISSING_DETAILS,
                        Datetime.now().addMinutes(15), sess != null ? sess.Last_Welcomed_At__c : null
                    ));
                    if (sendFinal) {
                        sendInteractivePromptSafe(
                            buildCandidateCreatedFollowUpPrompt(s, baseUrl, missingFields),
                            doneButtonJson(),
                            s.whatsappfrom__c
                        );
                    }
                } else if (isTypeMismatchRejection(s)) {
                    if (digits != null && sess != null && (sess.Pending_Service_Id__c == String.valueOf(s.Id)
                            || String.isNotBlank(sess.Pending_Step__c) || String.isNotBlank(sess.Selected_Type__c))) {
                        sessionUpdates.put(digits, updatedSession(
                            sess, digits, null, null, null, null, sess.Last_Welcomed_At__c
                        ));
                    }
                    if (sendFinal) {
                        String tplKey = s.Requested_Type__c == IntakeController.TYPE_RESUME
                            ? TPL_TYPE_MISMATCH_RESUME : TPL_TYPE_MISMATCH_JD;
                        String builtInMsg = s.Requested_Type__c == IntakeController.TYPE_RESUME
                            ? DEFAULT_TYPE_MISMATCH_RESUME : DEFAULT_TYPE_MISMATCH_JD;
                        sendInteractivePromptSafe(
                            resolveDynamicBody(tplKey, null, builtInMsg, new Map<String, String>{
                                'requestedType' => s.Requested_Type__c,
                                'detectedType'  => s.Detected_Type__c
                            }),
                            resolveDynamicButtons(tplKey, menuSwitchButtonsJson()),
                            s.whatsappfrom__c
                        );
                    }
                } else {
                    if (digits != null && sess != null && (sess.Pending_Service_Id__c == String.valueOf(s.Id)
                            || String.isNotBlank(sess.Pending_Step__c) || String.isNotBlank(sess.Selected_Type__c))) {
                        sessionUpdates.put(digits, updatedSession(
                            sess, digits, null, null, null, null, sess.Last_Welcomed_At__c
                        ));
                    }
                    if (sendFinal) sendWhatsAppSafe(buildFinalSummary(s, baseUrl), s.whatsappfrom__c);
                }
            }

            if (!sessionUpdates.isEmpty()) {
                Database.upsert(sessionUpdates.values(), WhatsApp_Chat_Session__c.Fields.Phone_Digits__c, false);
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
        String intro = resolveDynamicBody(TPL_FINAL_INTRO, ws?.Final_Intro_Text__c, DEFAULT_FINAL_INTRO, null);
        String footer = resolveDynamicBody(TPL_FINAL_FOOTER, ws?.Final_Footer_Text__c, DEFAULT_FINAL_FOOTER, null);
        Boolean isCompleted = (s.Status__c == 'Completed');
        Boolean isDuplicate = (s.Status__c == 'Duplicate');
        Boolean hasCandLink = (s.Account__c != null && s.Detected_Type__c == IntakeController.TYPE_RESUME);
        Boolean hasOppLink = (s.Opportunity__c != null);

        List<String> lines = new List<String>();
        if (isCompleted || isDuplicate) {
            lines.add(intro);
            lines.add('');
        }

        Boolean isMultiRecord = isCompleted && String.isNotBlank(s.Status_Message__c)
            && (s.Status_Message__c.contains('. Created ')
                || s.Status_Message__c.contains('. Updated ')
                || s.Status_Message__c.contains('; '));

        if (!isCompleted && String.isNotBlank(s.Status_Message__c)) {
            lines.add(forWhatsAppSender(s.Status_Message__c).left(500));
            if (isDuplicate && (hasCandLink || hasOppLink)) {
                lines.add('');
            }
        } else if (isCompleted && !hasCandLink && !hasOppLink && String.isNotBlank(s.Status_Message__c)) {
            lines.add(forWhatsAppSender(s.Status_Message__c).left(500));
        } else if (isMultiRecord) {
            lines.add(forWhatsAppSender(s.Status_Message__c).left(1500));
            lines.add('');
        }

        String completedPrefix = isCompleted ? 'Created ' : '';
        if (hasCandLink) {
            lines.add(completedPrefix + 'Candidate: ' + s.Account__r.Name + ' - ' + baseUrl + '/' + s.Account__c);
        }
        if (hasOppLink) {
            lines.add(completedPrefix + 'Job Description: ' + s.Opportunity__r.Name + ' - ' + baseUrl + '/' + s.Opportunity__c);
        }
        if (String.isNotBlank(footer)) {
            lines.add('');
            lines.add(footer);
        }
        return String.join(lines, '\n');
    }

    /** Sample WhatsApp messages built from active Reply Templates and saved wording settings. */
    public static Map<String, String> previewReplies() {
        String baseUrl = System.Url.getOrgDomainUrl().toExternalForm();
        WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
        String receipt = resolveDynamicBody(TPL_RECEIPT_DOC, ws?.Receipt_Document_Text__c, DEFAULT_RECEIPT_DOC,
            new Map<String, String>{ '0' => 'Priya_Resume.pdf', 'fileName' => 'Priya_Resume.pdf' });

        Service__c okSvc = new Service__c(
            Name = 'Priya_Resume.pdf',
            Status__c = 'Completed',
            Detected_Type__c = IntakeController.TYPE_RESUME,
            Status_Message__c = 'Created candidate Priya Sharma.',
            Account__c = '001000000000001AAA',
            Account__r = new Account(
                Name = 'Priya Sharma',
                Personal_Email__c = 'priya.sharma@example.com',
                Phone = '+91 98765 43210'
            )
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
        String titleText = resolveDynamicBody(TPL_WELCOME_TITLE, ws?.Welcome_Title_Text__c, DEFAULT_WELCOME_TITLE, null);
        String bodyPrompt = resolveDynamicBody(TPL_WELCOME_BODY, ws?.Welcome_Body_Text__c, DEFAULT_WELCOME_BODY,
            new Map<String, String>{ '0' => 'Priya', 'senderName' => 'Priya' });
        String missingFollowUp = buildCandidateCreatedFollowUpPrompt(okSvc, baseUrl, new List<String>{ 'LinkedIn URL' });
        String updatedConfirm = resolveDynamicBody(TPL_CANDIDATE_UPDATED, null, DEFAULT_CANDIDATE_UPDATED, new Map<String, String>{
            'candidateName'  => 'Priya Sharma',
            'link'           => baseUrl + '/001000000000001AAA',
            'updatedFields'  => 'LinkedIn URL',
            'actionSummary'  => 'Got it — I\'ve added *LinkedIn URL* to *Priya Sharma*\'s profile: ' + baseUrl + '/001000000000001AAA',
            'completionNote' => 'Everything is complete now. Send another resume or job description anytime!'
        });
        return new Map<String, String>{
            'welcomeTitle' => titleText,
            'welcomeBody' => bodyPrompt,
            'welcomeButtonsJson' => resolveDynamicButtons(TPL_WELCOME_BODY, welcomeButtonsJson()),
            'welcomeLogoUrl' => resolveWelcomeLogoUrl(ws),
            'welcomeGreetingUrl' => resolveWelcomeGreetingUrl(ws),
            'receipt' => receipt,
            'ok' => buildFinalSummary(okSvc, baseUrl),
            'duplicate' => buildFinalSummary(dupSvc, baseUrl),
            'rejected' => buildFinalSummary(rejSvc, baseUrl),
            'missingFollowUp' => missingFollowUp,
            'updatedConfirm' => updatedConfirm
        };
    }

    // =====================================================================
    // Interactive Welcome Menu & Chat Session helpers
    // =====================================================================

    private static Map<String, WhatsApp_Chat_Session__c> loadChatSessions(Set<String> phoneDigits) {
        Map<String, WhatsApp_Chat_Session__c> byPhone = new Map<String, WhatsApp_Chat_Session__c>();
        if (phoneDigits == null || phoneDigits.isEmpty()) return byPhone;
        for (WhatsApp_Chat_Session__c cs : [
            SELECT Id, Phone_Digits__c, Selected_Type__c, Pending_Service_Id__c, Pending_Step__c,
                   Expires_At__c, Last_Welcomed_At__c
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
        String pendingServiceId,
        String pendingStep,
        Datetime expiresAt,
        Datetime lastWelcomedAt
    ) {
        WhatsApp_Chat_Session__c cs = existing != null
            ? existing.clone(true, true, false, false)
            : new WhatsApp_Chat_Session__c(Phone_Digits__c = digits);
        cs.Phone_Digits__c = digits;
        cs.Selected_Type__c = selectedType;
        cs.Pending_Service_Id__c = pendingServiceId;
        cs.Pending_Step__c = pendingStep;
        cs.Expires_At__c = expiresAt;
        cs.Last_Welcomed_At__c = lastWelcomedAt;
        return cs;
    }

    private static Id safeId(String raw) {
        try { return String.isBlank(raw) ? null : (Id) raw.trim(); }
        catch (Exception e) { return null; }
    }

    private static String reviewStepFor(Service__c s) {
        if (s == null) return null;
        if (s.Detected_Type__c == IntakeController.TYPE_RESUME) return STEP_CONTACT;
        if (s.Detected_Type__c == IntakeController.TYPE_JD) {
            return s.Opportunity__c != null ? STEP_JD_DECISION : STEP_COMPANY;
        }
        return null;
    }

    private static void sendReviewPrompt(Service__c s, String step) {
        if (s == null || String.isBlank(step) || String.isBlank(s.whatsappfrom__c)) return;
        if (System.isFuture() || System.isBatch() || Limits.getFutureCalls() >= Limits.getLimitFutureCalls()) return;

        if (step == STEP_CONTACT) {
            String candName = extractAiCandidateName(s.AI_Response__c);
            String who = String.isNotBlank(candName) ? ('*' + candName + '*') : 'the candidate';
            String msg = resolveDynamicBody(TPL_MISSING_CONTACT, null, DEFAULT_MISSING_CONTACT, new Map<String, String>{
                'candidateName' => who, '0' => who
            });
            WhatsAppUtils.sendInteractivePrompt(msg, resolveDynamicButtons(TPL_MISSING_CONTACT, cancelButtonJson()), s.whatsappfrom__c);
        } else if (step == STEP_COMPANY) {
            String msg = resolveDynamicBody(TPL_MISSING_COMPANY, null, DEFAULT_MISSING_COMPANY, null);
            WhatsAppUtils.sendInteractivePrompt(msg, resolveDynamicButtons(TPL_MISSING_COMPANY, cancelButtonJson()), s.whatsappfrom__c);
        } else if (step == STEP_JD_DECISION) {
            String oppLabel = s.Opportunity__r != null && String.isNotBlank(s.Opportunity__r.Name)
                ? ('*' + s.Opportunity__r.Name + '*')
                : 'an existing Job Description';
            String msg = resolveDynamicBody(TPL_JD_DECISION, null, DEFAULT_JD_DECISION, new Map<String, String>{
                'opportunityName' => oppLabel, '0' => oppLabel
            });
            WhatsAppUtils.sendInteractivePrompt(msg, resolveDynamicButtons(TPL_JD_DECISION, jdDecisionButtonsJson()), s.whatsappfrom__c);
        }
    }

    private static List<String> missingCandidateFields(Account acc) {
        List<String> missing = new List<String>();
        if (acc == null) return missing;
        if (String.isBlank(acc.Personal_Email__c)) missing.add('Email');
        if (String.isBlank(acc.Phone)) missing.add('Phone number');
        if (String.isBlank(acc.LinkedIn__c)) missing.add('LinkedIn URL');
        return missing;
    }

    private static String formatHumanList(List<String> items) {
        if (items == null || items.isEmpty()) return '';
        if (items.size() == 1) return items[0];
        if (items.size() == 2) return items[0] + ' and ' + items[1];
        return String.join(new List<String>{ items[0], items[1] }, ', ') + ', and ' + items[2];
    }

    private static Boolean isClosingReply(String rawText) {
        if (String.isBlank(rawText)) return false;
        String normalized = rawText.toLowerCase().replaceAll('[!.?,]+$', '').normalizeSpace();
        return normalized == 'done' || normalized == 'skip' || normalized == 'no' || normalized == 'nope'
            || normalized == 'na' || normalized == 'n/a' || normalized == 'bye' || normalized == 'goodbye'
            || normalized == 'thanks' || normalized == 'thank you' || normalized == 'thx'
            || normalized == 'later' || normalized == 'not now' || normalized == 'nothing'
            || normalized == 'that\'s all' || normalized == 'thats all' || normalized == 'all set';
    }

    private static String buildCandidateCreatedFollowUpPrompt(Service__c s, String baseUrl, List<String> missingFields) {
        String candName = (s.Account__r != null && String.isNotBlank(s.Account__r.Name))
            ? s.Account__r.Name
            : 'the candidate';
        String link = baseUrl + '/' + s.Account__c;
        String missingText = formatHumanList(missingFields);
        String askLine = (missingFields.size() == 1)
            ? ('By the way, I didn\'t catch their *' + missingText + '* — if you happen to have it, just reply here and I\'ll add it for you.')
            : ('I\'m only missing their *' + missingText + '* — if you have them handy, feel free to reply here and I\'ll add them.');
        return resolveDynamicBody(TPL_MISSING_FIELDS, null, DEFAULT_MISSING_FIELDS, new Map<String, String>{
            'candidateName' => candName,
            'link'          => link,
            'missingFields' => missingText,
            'askLine'       => askLine
        });
    }

    private static String extractAiCandidateName(String rawJson) {
        Map<String, Object> parsed = AiJson.parse(rawJson);
        if (parsed == null) return null;
        List<Map<String, Object>> resumes = AiJson.objList(parsed, 'resumes');
        Map<String, Object> acc = !resumes.isEmpty() ? AiJson.obj(resumes[0], 'account') : AiJson.obj(parsed, 'account');
        if (acc == null) return null;
        String nm = AiJson.str(acc, 'name');
        if (nm != null) return nm;
        String fn = AiJson.str(acc, 'firstName'), ln = AiJson.str(acc, 'lastName');
        return (fn != null || ln != null) ? ((fn == null ? '' : fn) + ' ' + (ln == null ? '' : ln)).trim() : null;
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
        Id pendingServiceId,
        String pendingStep,
        WhatsApp_Setting__mdt ws,
        CollectResult out
    ) {
        Boolean hasActiveSelection = (sess != null && sess.Expires_At__c != null
            && sess.Expires_At__c > Datetime.now() && String.isNotBlank(sess.Selected_Type__c));

        if (replyId == BTN_DONE) {
            if (pendingServiceId == null || pendingStep != STEP_MISSING_DETAILS) {
                out.textReplies.add(new ReplyNotice(replyTo, 'That prompt is already completed or expired. Send another Resume or Job Description anytime, or type *Hi* to open the menu.'));
                return;
            }
            if (digits != null) {
                out.sessionsByDigits.put(digits, updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ));
            }
            out.textReplies.add(new ReplyNotice(replyTo, resolveDynamicBody(TPL_CLOSING_REPLY, null, DEFAULT_CLOSING_REPLY, null)));
            return;
        }
        if (replyId == BTN_VOICE_CONFIRM) {
            if (pendingServiceId == null || pendingStep != STEP_VOICE_CONFIRM) {
                out.textReplies.add(new ReplyNotice(replyTo, 'That voice confirmation has already been completed or expired — nothing was changed.'));
                return;
            }
            if (digits != null) {
                out.sessionsByDigits.put(digits, updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ));
            }
            out.followUpEvents.add(buildFollowUpEvent(pendingServiceId, STEP_VOICE_CONFIRM, new Map<String, Object>{
                'replyTo' => replyTo,
                'digits'  => digits
            }));
            return;
        }
        if (replyId == BTN_CONFIRM_DELETE) {
            if (pendingServiceId == null || pendingStep != STEP_CONFIRM_DELETE) {
                out.textReplies.add(new ReplyNotice(replyTo, 'That delete confirmation has already been completed or expired — nothing was changed. Send `delete last` or `delete Job Description : <Name>` for a new delete, or type *Hi* for the menu.'));
                return;
            }
            if (digits != null) {
                out.sessionsByDigits.put(digits, updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ));
            }
            out.followUpEvents.add(buildFollowUpEvent(pendingServiceId, STEP_CONFIRM_DELETE, new Map<String, Object>{
                'replyTo' => replyTo,
                'digits'  => digits
            }));
            return;
        }
        if (replyId == BTN_CANCEL) {
            if (pendingServiceId == null && String.isBlank(pendingStep) && !hasActiveSelection) {
                out.textReplies.add(new ReplyNotice(replyTo, 'That action is already completed or expired — nothing was changed. Send a Resume or Job Description anytime, or type *Hi* to open the menu.'));
                return;
            }
            Boolean wasDelete = (pendingStep == STEP_CONFIRM_DELETE);
            if (!wasDelete && pendingServiceId != null) {
                cancelPendingService(pendingServiceId);
            }
            if (digits != null) {
                out.sessionsByDigits.put(digits, updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ));
            }
            out.textReplies.add(new ReplyNotice(replyTo, wasDelete
                ? 'No problem — nothing was deleted. The record stays in Salesforce.'
                : 'Cancelled. Send a Resume or Job Description anytime, or type *Hi* to open the menu.'));
            return;
        }
        if (replyId == BTN_JD_EXISTING || replyId == BTN_JD_NEW) {
            if (pendingServiceId == null || pendingStep != STEP_JD_DECISION) {
                out.textReplies.add(new ReplyNotice(replyTo, 'That Job Description prompt has already been completed or expired. Please send the Job Description again or type *Hi* to open the menu.'));
                return;
            }
            if (ws == null || ws.Send_Receipt_Reply__c != false) {
                out.textReplies.add(new ReplyNotice(replyTo, 'Thanks! Updating the Job Description in Salesforce now...'));
            }
            out.followUpEvents.add(buildFollowUpEvent(pendingServiceId, STEP_JD_DECISION, new Map<String, Object>{
                'useExisting' => (replyId == BTN_JD_EXISTING),
                'replyTo'     => replyTo,
                'digits'      => digits
            }));
            return;
        }
        if (replyId == BTN_MENU) {
            out.welcomeNotices.add(buildWelcomeNotice(replyTo, matchedUser, ws, false));
            if (digits != null) {
                out.sessionsByDigits.put(digits, updatedSession(sess, digits, null, null, null, null, Datetime.now()));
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
        if (hasActiveSelection) {
            String activeWhat = sess.Selected_Type__c == 'Content Text'
                ? 'pasted Resume or Job Description text'
                : sess.Selected_Type__c;
            out.promptNotices.add(buildPromptNotice(
                replyTo,
                'You already have *' + sess.Selected_Type__c + '* selected. Please send your '
                    + activeWhat + ', or tap *Change Option* first if you want to switch.',
                menuSwitchButtonsJson()
            ));
            return;
        }
        if (digits != null) {
            out.sessionsByDigits.put(digits, updatedSession(
                sess, digits, selection, null, null, Datetime.now().addMinutes(30),
                sess != null ? sess.Last_Welcomed_At__c : null
            ));
        }
        out.promptNotices.add(buildPromptNotice(replyTo, guidance, menuSwitchButtonsJson()));
    }

    private static void cancelPendingService(Id serviceId) {
        try {
            List<Service__c> rows = [SELECT Id, Status__c FROM Service__c WHERE Id = :serviceId LIMIT 1];
            if (!rows.isEmpty() && rows[0].Status__c == IntakeProcessor.STATUS_NEEDS_REVIEW) {
                update new Service__c(
                    Id = serviceId,
                    Status__c = 'Rejected',
                    Acknowledged__c = true,
                    Status_Message__c = 'Cancelled by sender on WhatsApp.'
                );
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'WhatsAppWebhook', 'cancelPendingService');
        }
    }

    private static void handlePendingFollowUp(
        Id pendingServiceId,
        String pendingStep,
        String trimmedText,
        String replyTo,
        String digits,
        User matchedUser,
        WhatsApp_Chat_Session__c sess,
        CollectResult out
    ) {
        if (pendingStep == STEP_VOICE_CONFIRM) {
            String low = trimmedText == null ? '' : trimmedText.toLowerCase().replaceAll('[!.?,]+$', '').normalizeSpace();
            if (low == 'confirm' || low == 'yes' || low == 'ok' || low == 'okay' || low == 'proceed' || low == 'save' || low == 'done') {
                handleInteractiveReply(BTN_VOICE_CONFIRM, replyTo, digits, matchedUser, sess, pendingServiceId, pendingStep, null, out);
            } else if (low == 'cancel' || low == 'no' || low == 'nope' || low == 'discard' || isClosingReply(trimmedText)) {
                handleInteractiveReply(BTN_CANCEL, replyTo, digits, matchedUser, sess, pendingServiceId, pendingStep, null, out);
            } else {
                out.followUpEvents.add(buildFollowUpEvent(pendingServiceId, 'voice_patch', new Map<String, Object>{
                    'text'    => trimmedText,
                    'replyTo' => replyTo,
                    'digits'  => digits
                }));
            }
            return;
        }
        if (pendingStep == STEP_CONFIRM_DELETE) {
            String low = trimmedText == null ? '' : trimmedText.toLowerCase().replaceAll('[!.?,]+$', '').normalizeSpace();
            if (low == 'confirm' || low == 'confirm delete' || low == 'yes' || low == 'delete' || low == 'ok') {
                handleInteractiveReply(BTN_CONFIRM_DELETE, replyTo, digits, matchedUser, sess, pendingServiceId, pendingStep, null, out);
            } else if (low == 'cancel' || low == 'no' || low == 'nope' || low == 'keep' || isClosingReply(trimmedText)) {
                handleInteractiveReply(BTN_CANCEL, replyTo, digits, matchedUser, sess, pendingServiceId, pendingStep, null, out);
            } else {
                out.promptNotices.add(buildPromptNotice(
                    replyTo,
                    'Please tap *Confirm Delete* to remove that record from Salesforce, or *Cancel* to keep it.',
                    confirmDeleteButtonsJson()
                ));
            }
            return;
        }
        if (pendingStep == STEP_MISSING_DETAILS && (isClosingReply(trimmedText) || (trimmedText != null && trimmedText.toLowerCase().trim() == 'cancel'))) {
            handleInteractiveReply(BTN_DONE, replyTo, digits, matchedUser, sess, pendingServiceId, pendingStep, null, out);
            return;
        }
        if (trimmedText != null && trimmedText.toLowerCase().trim() == 'cancel') {
            handleInteractiveReply(BTN_CANCEL, replyTo, digits, matchedUser, sess, pendingServiceId, pendingStep, null, out);
            return;
        }

        List<Service__c> rows = [
            SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, Client_Name__c,
                   Account__c, Account__r.Name, Account__r.Personal_Email__c, Account__r.Phone, Account__r.LinkedIn__c,
                   Opportunity__c, Opportunity__r.Name
            FROM Service__c
            WHERE Id = :pendingServiceId
            LIMIT 1
        ];
        if (rows.isEmpty()) {
            if (digits != null) {
                out.sessionsByDigits.put(digits, updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ));
            }
            out.textReplies.add(new ReplyNotice(replyTo, 'That submission is no longer open. Send a file anytime, or type *Hi* for the menu.'));
            return;
        }
        Service__c svc = rows[0];
        WhatsApp_Setting__mdt ws = WhatsAppUtils.getSetting();
        Boolean sendReceipt = (ws == null || ws.Send_Receipt_Reply__c != false);

        if (pendingStep == STEP_MISSING_DETAILS) {
            if (svc.Account__c == null) {
                if (digits != null) {
                    out.sessionsByDigits.put(digits, updatedSession(
                        sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                    ));
                }
                out.textReplies.add(new ReplyNotice(replyTo, 'This candidate profile is already set. Send a file anytime, or type *Hi* for the menu.'));
                return;
            }
            Map<String, String> parsed = parseFollowUpContact(trimmedText);
            String email = parsed.get('email');
            String phone = parsed.get('phone');
            String linkedIn = parsed.get('linkedIn');
            if (String.isBlank(email) && String.isBlank(phone) && String.isBlank(linkedIn)) {
                if (detectInvalidLinkedInAttempt(trimmedText)) {
                    out.promptNotices.add(buildPromptNotice(
                        replyTo,
                        resolveDynamicBody(TPL_INVALID_LINKEDIN, null, DEFAULT_INVALID_LINKEDIN, null),
                        doneButtonJson()
                    ));
                    return;
                }
                List<String> stillMissing = missingCandidateFields(svc.Account__r);
                String needed = stillMissing.isEmpty() ? 'contact detail' : formatHumanList(stillMissing);
                out.promptNotices.add(buildPromptNotice(replyTo,
                    'I didn\'t spot a *' + needed + '* in that message.\nJust send it here (for example `linkedin.com/in/...`), or tap *Done* if you\'d like to skip it.',
                    doneButtonJson()));
                return;
            }
            if (digits != null) {
                out.sessionsByDigits.put(digits, updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ));
            }
            out.followUpEvents.add(buildFollowUpEvent(svc.Id, STEP_MISSING_DETAILS, new Map<String, Object>{
                'email'    => email,
                'phone'    => phone,
                'linkedIn' => linkedIn,
                'replyTo'  => replyTo,
                'digits'   => digits
            }));
            return;
        }

        if (svc.Status__c != IntakeProcessor.STATUS_NEEDS_REVIEW) {
            if (digits != null) {
                out.sessionsByDigits.put(digits, updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ));
            }
            out.textReplies.add(new ReplyNotice(replyTo, 'This submission is already finished. Type *Hi* anytime to start a new one.'));
        } else if (pendingStep == STEP_CONTACT) {
            Map<String, String> parsed = parseFollowUpContact(trimmedText);
            String email = parsed.get('email');
            String phone = parsed.get('phone');
            String linkedIn = parsed.get('linkedIn');
            if (String.isBlank(email) && String.isBlank(phone) && String.isBlank(linkedIn)) {
                if (detectInvalidLinkedInAttempt(trimmedText)) {
                    out.promptNotices.add(buildPromptNotice(
                        replyTo,
                        resolveDynamicBody(TPL_INVALID_LINKEDIN, null, DEFAULT_INVALID_LINKEDIN, null),
                        cancelButtonJson()
                    ));
                    return;
                }
                out.promptNotices.add(buildPromptNotice(replyTo,
                    'I didn\'t find a valid Email, Phone number, or LinkedIn link in that reply.\n'
                    + 'Please send at least one (for example: `name@company.com`, `+91 9876543210`, or `linkedin.com/in/...`).',
                    cancelButtonJson()));
                return;
            }
            if (String.isBlank(svc.AI_Response__c)) {
                out.textReplies.add(new ReplyNotice(replyTo, 'The original resume data could not be loaded. Please send the resume file again.'));
                return;
            }
            if (sendReceipt) {
                out.textReplies.add(new ReplyNotice(replyTo, 'Thanks! I\'ve got those details — creating the Candidate profile now...'));
            }
            out.followUpEvents.add(buildFollowUpEvent(svc.Id, STEP_CONTACT, new Map<String, Object>{
                'email'    => email,
                'phone'    => phone,
                'linkedIn' => linkedIn,
                'replyTo'  => replyTo,
                'digits'   => digits
            }));
        } else if (pendingStep == STEP_COMPANY) {
            String client = parseCompanyName(trimmedText);
            if (String.isBlank(client) || client.length() < 2) {
                out.promptNotices.add(buildPromptNotice(replyTo,
                    'Please reply with the *Client / Company Name* (at least 2 characters).', cancelButtonJson()));
                return;
            }
            if (String.isBlank(svc.AI_Response__c)) {
                out.textReplies.add(new ReplyNotice(replyTo, 'The original Job Description data could not be loaded. Please send the file again.'));
                return;
            }
            if (sendReceipt) {
                out.textReplies.add(new ReplyNotice(replyTo, 'Thanks! Creating the Job Description for *' + client + '* now...'));
            }
            out.followUpEvents.add(buildFollowUpEvent(svc.Id, STEP_COMPANY, new Map<String, Object>{
                'client'  => client,
                'replyTo' => replyTo,
                'digits'  => digits
            }));
        } else if (pendingStep == STEP_JD_DECISION) {
            String low = trimmedText == null ? '' : trimmedText.toLowerCase().trim();
            if (low == 'existing' || low == 'use existing' || low == '1' || low == 'new' || low == 'create new' || low == '2') {
                Boolean useExisting = (low == 'existing' || low == 'use existing' || low == '1');
                if (sendReceipt) {
                    out.textReplies.add(new ReplyNotice(replyTo, 'Thanks! Updating the Job Description in Salesforce now...'));
                }
                out.followUpEvents.add(buildFollowUpEvent(svc.Id, STEP_JD_DECISION, new Map<String, Object>{
                    'useExisting' => useExisting,
                    'replyTo'     => replyTo,
                    'digits'      => digits
                }));
            } else {
                out.promptNotices.add(buildPromptNotice(replyTo,
                    'Please tap *Use Existing* or *Create New* (or tap *Cancel*).', jdDecisionButtonsJson()));
            }
        }
    }

    /**
     * Executes conversational follow-up completions from WhatsAppIntakeEventTrigger
     * under the licensed internal user so ContentDocumentLink visibility and CRM DML succeed.
     */
    public static void handleFollowUpEvents(List<WhatsApp_Intake_Event__e> events) {
        if (events == null || events.isEmpty()) return;

        Set<Id> serviceIds = new Set<Id>();
        Set<String> phoneDigits = new Set<String>();
        List<Map<String, Object>> payloads = new List<Map<String, Object>>();

        for (WhatsApp_Intake_Event__e ev : events) {
            Id svcId = safeId(ev.Service_Id__c);
            if (svcId != null) serviceIds.add(svcId);
            Map<String, Object> p = new Map<String, Object>();
            if (String.isNotBlank(ev.Payload__c)) {
                try {
                    p = (Map<String, Object>) JSON.deserializeUntyped(ev.Payload__c);
                } catch (Exception ignore) {}
            }
            String d = (String) p.get('digits');
            if (String.isNotBlank(d)) phoneDigits.add(d);
            payloads.add(p);
        }

        Map<Id, Service__c> servicesById = serviceIds.isEmpty()
            ? new Map<Id, Service__c>()
            : new Map<Id, Service__c>([
                SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, Client_Name__c,
                       whatsappfrom__c, Account__c, Account__r.Name, Account__r.Personal_Email__c, Account__r.Phone, Account__r.LinkedIn__c,
                       Opportunity__c, Opportunity__r.Name, Job_Description__c, Job_Description__r.Name
                FROM Service__c
                WHERE Id IN :serviceIds
            ]);
        Map<String, WhatsApp_Chat_Session__c> sessionsByDigits = loadChatSessions(phoneDigits);

        for (Integer i = 0; i < events.size(); i++) {
            WhatsApp_Intake_Event__e ev = events[i];
            Map<String, Object> p = payloads[i];
            Id svcId = safeId(ev.Service_Id__c);
            Service__c svc = svcId != null ? servicesById.get(svcId) : null;
            String replyTo = firstNonBlank((String) p.get('replyTo'), svc != null ? svc.whatsappfrom__c : null);
            String digits = firstNonBlank((String) p.get('digits'), AiJson.digitsOnly(replyTo));
            if (svc == null) continue;

            WhatsApp_Chat_Session__c sess = digits != null ? sessionsByDigits.get(digits) : null;
            if (ev.Action__c == STEP_CONTACT) {
                completePendingResumeContact(svc, (String) p.get('email'), (String) p.get('phone'), (String) p.get('linkedIn'), replyTo);
            } else if (ev.Action__c == STEP_COMPANY) {
                completePendingJdCompany(svc, (String) p.get('client'), replyTo, digits, sess);
            } else if (ev.Action__c == STEP_JD_DECISION) {
                completePendingJdDecision(svc, p.get('useExisting') == true, replyTo, digits, sess);
            } else if (ev.Action__c == STEP_MISSING_DETAILS) {
                updateMissingCandidateFields(svc, (String) p.get('email'), (String) p.get('phone'), (String) p.get('linkedIn'), replyTo, digits, sess);
            } else if (ev.Action__c == STEP_CONFIRM_DELETE) {
                executeConfirmDelete(svc, replyTo, digits, sess);
            } else if (ev.Action__c == STEP_VOICE_CONFIRM) {
                WhatsAppVoiceService.executeConfirmedVoiceAction(svc, sess);
            } else if (ev.Action__c == 'voice_patch') {
                if (!Test.isRunningTest() && Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()) {
                    System.enqueueJob(new WhatsAppVoiceService.PatchDraftQueueable(svc.Id, (String) p.get('text'), replyTo, digits));
                }
            } else if (ev.Action__c == 'VoiceReply') {
                String msgText = (String) p.get('text');
                String btnJson = (String) p.get('buttons');
                if (String.isNotBlank(btnJson)) {
                    sendInteractivePromptSafe(msgText, btnJson, replyTo);
                } else {
                    sendWhatsAppSafe(msgText, replyTo);
                }
            }
        }
    }

    private static Boolean isTypeMismatchRejection(Service__c s) {
        return s != null
            && s.Status__c == 'Rejected'
            && String.isNotBlank(s.Requested_Type__c)
            && String.isNotBlank(s.Detected_Type__c)
            && s.Detected_Type__c != 'Other'
            && s.Requested_Type__c != s.Detected_Type__c;
    }

    @TestVisible
    private static Map<String, String> parseDeleteCommand(String rawText) {
        if (String.isBlank(rawText)) return null;
        String trimmed = rawText.normalizeSpace();
        if (trimmed.length() > 160) return null;
        String low = trimmed.toLowerCase();
        if (!(low == 'delete' || low == 'remove'
                || low.startsWith('delete ') || low.startsWith('remove ')
                || low.startsWith('please delete ') || low.startsWith('please remove '))) {
            return null;
        }

        String work = trimmed.replaceFirst('(?i)^(?:please\\s+)?(?:delete|remove)\\s*', '').trim();
        work = work.replaceFirst('(?i)^(?:this|the|that|my|last|recent|latest)\\s*', '').trim();

        String typeHint = null;
        if (work.toLowerCase().startsWith('job description')) {
            typeHint = IntakeController.TYPE_JD;
            work = work.substring('job description'.length()).trim();
        } else if (work.toLowerCase() == 'jd' || work.toLowerCase().startsWith('jd ') || work.toLowerCase().startsWith('jd:') || work.toLowerCase().startsWith('jd-')) {
            typeHint = IntakeController.TYPE_JD;
            work = work.substring(2).trim();
        } else if (work.toLowerCase().startsWith('candidate')) {
            typeHint = IntakeController.TYPE_RESUME;
            work = work.substring('candidate'.length()).trim();
        } else if (work.toLowerCase().startsWith('resume')) {
            typeHint = IntakeController.TYPE_RESUME;
            work = work.substring('resume'.length()).trim();
        }

        work = work.replaceFirst('^[:\\-]+\\s*', '').trim();
        String nameHint = (String.isBlank(work)
            || work.equalsIgnoreCase('record') || work.equalsIgnoreCase('it')
            || work.equalsIgnoreCase('this') || work.equalsIgnoreCase('last'))
            ? null : work;

        return new Map<String, String>{
            'typeHint' => typeHint,
            'nameHint' => nameHint
        };
    }

    private static void handleDeleteRequest(
        Map<String, String> delCmd,
        String replyTo,
        String digits,
        WhatsApp_Chat_Session__c sess,
        CollectResult out
    ) {
        Service__c target = findDeleteTargetService(digits, delCmd.get('typeHint'), delCmd.get('nameHint'));
        if (target == null) {
            out.textReplies.add(new ReplyNotice(
                replyTo,
                resolveDynamicBody(TPL_DELETE_NOT_FOUND, null, DEFAULT_DELETE_NOT_FOUND, null)
            ));
            return;
        }
        String recLabel = formatDeleteRecordLabel(target);
        if (digits != null) {
            out.sessionsByDigits.put(digits, updatedSession(
                sess, digits, null, String.valueOf(target.Id), STEP_CONFIRM_DELETE,
                Datetime.now().addMinutes(10), sess != null ? sess.Last_Welcomed_At__c : null
            ));
        }
        String body = resolveDynamicBody(TPL_DELETE_CONFIRM, null, DEFAULT_DELETE_CONFIRM, new Map<String, String>{
            'recordLabel' => recLabel
        });
        out.promptNotices.add(buildPromptNotice(replyTo, body, confirmDeleteButtonsJson()));
    }

    public static Service__c findDeleteTargetService(String digits, String typeHint, String nameHint) {
        if (String.isBlank(digits)) return null;
        String needle = String.isBlank(nameHint) ? null : nameHint.toLowerCase().trim();
        Service__c firstTypeMatch = null;
        Service__c firstNameMatch = null;

        for (Service__c s : [
            SELECT Id, Name, Status__c, Detected_Type__c, whatsappfrom__c,
                   Account__c, Account__r.Name, Opportunity__c, Opportunity__r.Name,
                   Job_Description__c, Job_Description__r.Name, LastModifiedDate
            FROM Service__c
            WHERE Status__c = 'Completed'
              AND Source_Channel__c = :CHANNEL
              AND (Account__c != null OR Opportunity__c != null OR Job_Description__c != null)
            ORDER BY LastModifiedDate DESC
            LIMIT 100
        ]) {
            if (AiJson.digitsOnly(s.whatsappfrom__c) != digits) continue;
            Boolean typeMatches = (typeHint == null || s.Detected_Type__c == typeHint);
            if (!typeMatches) continue;

            if (needle == null) {
                return s;
            }
            if (firstTypeMatch == null) firstTypeMatch = s;

            String oppName = s.Opportunity__r != null && s.Opportunity__r.Name != null ? s.Opportunity__r.Name.toLowerCase() : '';
            String jdName = s.Job_Description__r != null && s.Job_Description__r.Name != null ? s.Job_Description__r.Name.toLowerCase() : '';
            String accName = s.Account__r != null && s.Account__r.Name != null ? s.Account__r.Name.toLowerCase() : '';
            String svcName = s.Name != null ? s.Name.toLowerCase() : '';

            if (oppName == needle || jdName == needle || accName == needle || svcName == needle) {
                return s;
            }
            if (firstNameMatch == null && (oppName.contains(needle) || jdName.contains(needle)
                    || accName.contains(needle) || svcName.contains(needle))) {
                firstNameMatch = s;
            }
        }
        return firstNameMatch;
    }

    public static String formatDeleteRecordLabel(Service__c s) {
        if (s == null) return 'this record';
        if (s.Detected_Type__c == IntakeController.TYPE_JD) {
            String jdTitle = (s.Opportunity__r != null && String.isNotBlank(s.Opportunity__r.Name))
                ? s.Opportunity__r.Name
                : ((s.Job_Description__r != null && String.isNotBlank(s.Job_Description__r.Name)) ? s.Job_Description__r.Name : s.Name);
            return 'Job Description: *' + jdTitle + '*';
        }
        String candTitle = (s.Account__r != null && String.isNotBlank(s.Account__r.Name))
            ? s.Account__r.Name : s.Name;
        return 'Candidate: *' + candTitle + '*';
    }

    private static void executeConfirmDelete(
        Service__c svc,
        String replyTo,
        String digits,
        WhatsApp_Chat_Session__c sess
    ) {
        String recLabel = formatDeleteRecordLabel(svc);
        try {
            if (svc.Status__c != 'Completed' || (svc.Account__c == null && svc.Opportunity__c == null && svc.Job_Description__c == null)) {
                sendWhatsAppSafe('That record has already been deleted or is no longer active.', replyTo);
                return;
            }

            Id accId = svc.Account__c;
            Id oppId = svc.Opportunity__c;
            Id jdId = svc.Job_Description__c;
            String dt = svc.Detected_Type__c;

            // Unlink & reset checksum first so re-uploading the corrected file never hits a duplicate block
            svc.Status__c = 'Rejected';
            svc.Acknowledged__c = true;
            svc.File_Checksum__c = null;
            svc.Account__c = null;
            svc.Opportunity__c = null;
            svc.Job_Description__c = null;
            svc.Status_Message__c = 'Deleted from Salesforce via WhatsApp.';
            update svc;

            if (dt == IntakeController.TYPE_RESUME && accId != null) {
                Integer otherActiveRefs = [
                    SELECT COUNT() FROM Service__c
                    WHERE Account__c = :accId AND Id != :svc.Id AND Status__c = 'Completed'
                ];
                if (otherActiveRefs == 0) {
                    List<Service__c> staleLinks = [SELECT Id FROM Service__c WHERE Account__c = :accId];
                    for (Service__c st : staleLinks) st.Account__c = null;
                    if (!staleLinks.isEmpty()) update staleLinks;
                    delete new Account(Id = accId);
                }
            } else if (dt == IntakeController.TYPE_JD) {
                if (jdId != null) {
                    List<Opportunity> oppClear = [SELECT Id FROM Opportunity WHERE JD_Lookup__c = :jdId];
                    for (Opportunity o : oppClear) o.JD_Lookup__c = null;
                    if (!oppClear.isEmpty()) update oppClear;

                    List<Service__c> staleJdLinks = [SELECT Id FROM Service__c WHERE Job_Description__c = :jdId];
                    for (Service__c st : staleJdLinks) st.Job_Description__c = null;
                    if (!staleJdLinks.isEmpty()) update staleJdLinks;
                    delete new Job_Description__c(Id = jdId);
                }
                if (oppId != null) {
                    Integer remainingJds = [SELECT COUNT() FROM Job_Description__c WHERE Opportunity__c = :oppId];
                    Integer otherOppSvcs = [
                        SELECT COUNT() FROM Service__c
                        WHERE Opportunity__c = :oppId AND Id != :svc.Id AND Status__c = 'Completed'
                    ];
                    if (remainingJds == 0 && otherOppSvcs == 0) {
                        List<Service__c> staleOppLinks = [SELECT Id FROM Service__c WHERE Opportunity__c = :oppId];
                        for (Service__c st : staleOppLinks) st.Opportunity__c = null;
                        if (!staleOppLinks.isEmpty()) update staleOppLinks;
                        delete new Opportunity(Id = oppId);
                    }
                }
            }

            if (digits != null) {
                Database.upsert(updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ), WhatsApp_Chat_Session__c.Fields.Phone_Digits__c, false);
            }

            String confirmBody = resolveDynamicBody(TPL_DELETE_CONFIRMED, null, DEFAULT_DELETE_CONFIRMED, new Map<String, String>{
                'recordLabel' => recLabel
            });
            sendWhatsAppSafe(confirmBody, replyTo);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'WhatsAppWebhook', 'executeConfirmDelete');
            sendWhatsAppSafe('Could not delete ' + recLabel + ': ' + e.getMessage(), replyTo);
        }
    }

    private static Boolean hasExplicitUpdatePrefix(String rawText) {
        if (String.isBlank(rawText)) return false;
        String low = rawText.normalizeSpace().toLowerCase();
        return Pattern.matches('^(?:please\\s+)?(?:update|change|correct|edit|fix|add|set|wrong|actually|sorry)\\b.*', low);
    }

    private static Boolean detectInvalidLinkedInAttempt(String rawText) {
        if (String.isBlank(rawText)) return false;
        String low = rawText.normalizeSpace().toLowerCase();
        if (low.contains('linkedin.com')
                || Pattern.matches('^(?:please\\s+)?(?:update|change|correct|edit|fix|add|set)\\s+linkedin\\b.*', low)) {
            return true;
        }
        return Pattern.compile('\\bhttps?://[^\\s]+').matcher(low).find();
    }

    private static Service__c findRecentCompletedCandidateService(String digits, Boolean explicitUpdate) {
        if (String.isBlank(digits)) return null;
        Datetime cutoff = explicitUpdate == true ? Datetime.now().addHours(-24) : Datetime.now().addHours(-2);
        for (Service__c s : [
            SELECT Id, Status__c, Detected_Type__c, whatsappfrom__c, Account__c, Account__r.Name, LastModifiedDate
            FROM Service__c
            WHERE Status__c = 'Completed'
              AND LastModifiedDate >= :cutoff
            ORDER BY LastModifiedDate DESC
            LIMIT 50
        ]) {
            if (AiJson.digitsOnly(s.whatsappfrom__c) != digits) continue;
            if (s.Detected_Type__c == IntakeController.TYPE_RESUME && s.Account__c != null) {
                return s;
            }
            if (explicitUpdate != true) {
                return null;
            }
        }
        return null;
    }

    private static void updateMissingCandidateFields(
        Service__c svc,
        String email,
        String phone,
        String linkedIn,
        String replyTo,
        String digits,
        WhatsApp_Chat_Session__c sess
    ) {
        if (svc.Account__c == null) return;
        try {
            List<Account> accs = [
                SELECT Id, Name, Personal_Email__c, Phone, Phone_Normalized__c, LinkedIn__c
                FROM Account
                WHERE Id = :svc.Account__c
                LIMIT 1
            ];
            if (accs.isEmpty()) return;
            Account acc = accs[0];
            List<String> added = new List<String>();
            List<String> updatedFields = new List<String>();

            Account updAcc = new Account(Id = acc.Id);
            Boolean setEmail = false, setPhone = false, setLinkedIn = false;

            if (String.isNotBlank(email)) {
                String cleanEmail = email.left(80);
                if (String.isBlank(acc.Personal_Email__c)) {
                    updAcc.Personal_Email__c = cleanEmail;
                    added.add('Email');
                    setEmail = true;
                } else if (!cleanEmail.equalsIgnoreCase(acc.Personal_Email__c.trim())) {
                    updAcc.Personal_Email__c = cleanEmail;
                    updatedFields.add('Email');
                    setEmail = true;
                }
            }
            if (String.isNotBlank(phone)) {
                String cleanPhone = phone.left(40);
                String newDigits = AiJson.digitsOnly(cleanPhone);
                String oldDigits = AiJson.digitsOnly(acc.Phone);
                if (String.isBlank(acc.Phone)) {
                    updAcc.Phone = cleanPhone;
                    updAcc.Phone_Normalized__c = newDigits;
                    added.add('Phone number');
                    setPhone = true;
                } else if (newDigits != oldDigits || cleanPhone.trim() != acc.Phone.trim()) {
                    updAcc.Phone = cleanPhone;
                    updAcc.Phone_Normalized__c = newDigits;
                    updatedFields.add('Phone number');
                    setPhone = true;
                }
            }
            if (String.isNotBlank(linkedIn)) {
                String validLi = AiJson.validatePersonalLinkedIn(linkedIn);
                if (validLi == null) {
                    sendWhatsAppSafe(resolveDynamicBody(TPL_INVALID_LINKEDIN, null, DEFAULT_INVALID_LINKEDIN, null), replyTo);
                    return;
                }
                String cleanLi = validLi.left(255);
                String newLiNorm = AiJson.normalizeUrl(cleanLi);
                String oldLiNorm = AiJson.normalizeUrl(acc.LinkedIn__c);
                if (String.isBlank(acc.LinkedIn__c)) {
                    updAcc.LinkedIn__c = cleanLi;
                    added.add('LinkedIn URL');
                    setLinkedIn = true;
                } else if ((newLiNorm != null && newLiNorm != oldLiNorm)
                        || !cleanLi.equalsIgnoreCase(acc.LinkedIn__c.trim())) {
                    updAcc.LinkedIn__c = cleanLi;
                    updatedFields.add('LinkedIn URL');
                    setLinkedIn = true;
                }
            }

            if (setEmail || setPhone || setLinkedIn) {
                update updAcc;
                List<Contact> cts = [
                    SELECT Id, Email, Personal_Email__c, Phone, LinkedIn__c
                    FROM Contact
                    WHERE AccountId = :acc.Id AND Candidate_Contact__c = true
                    LIMIT 1
                ];
                if (!cts.isEmpty()) {
                    Contact ct = new Contact(Id = cts[0].Id);
                    if (setEmail) {
                        ct.Email = updAcc.Personal_Email__c;
                        ct.Personal_Email__c = updAcc.Personal_Email__c;
                    }
                    if (setPhone) ct.Phone = updAcc.Phone;
                    if (setLinkedIn) ct.LinkedIn__c = updAcc.LinkedIn__c;
                    update ct;
                }
            }

            if (digits != null) {
                Database.upsert(updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ), WhatsApp_Chat_Session__c.Fields.Phone_Digits__c, false);
            }

            Account afterAcc = new Account(
                Personal_Email__c = setEmail ? updAcc.Personal_Email__c : acc.Personal_Email__c,
                Phone = setPhone ? updAcc.Phone : acc.Phone,
                LinkedIn__c = setLinkedIn ? updAcc.LinkedIn__c : acc.LinkedIn__c
            );
            List<String> stillMissing = missingCandidateFields(afterAcc);

            String baseUrl = System.Url.getOrgDomainUrl().toExternalForm();
            String link = baseUrl + '/' + acc.Id;
            String msg;
            if (!updatedFields.isEmpty() || !added.isEmpty()) {
                String actionSummary;
                String changedSummary;
                if (!updatedFields.isEmpty() && !added.isEmpty()) {
                    changedSummary = formatHumanList(updatedFields) + ' and ' + formatHumanList(added);
                    actionSummary = 'Got it — I\'ve updated *' + formatHumanList(updatedFields) + '* and added *' + formatHumanList(added)
                        + '* on *' + acc.Name + '*\'s profile: ' + link;
                } else if (!updatedFields.isEmpty()) {
                    changedSummary = formatHumanList(updatedFields);
                    actionSummary = 'Got it — I\'ve updated *' + changedSummary + '* on *' + acc.Name + '*\'s profile: ' + link;
                } else {
                    changedSummary = formatHumanList(added);
                    actionSummary = 'Got it — I\'ve added *' + changedSummary + '* to *' + acc.Name + '*\'s profile: ' + link;
                }
                String completionNote = stillMissing.isEmpty()
                    ? 'Everything is complete now. Send another resume or job description anytime!'
                    : ('By the way, their *' + formatHumanList(stillMissing) + '* '
                        + (stillMissing.size() == 1 ? 'is' : 'are') + ' still blank — reply with '
                        + (stillMissing.size() == 1 ? 'it' : 'them') + ' if you\'d like, or send another file anytime.');
                msg = resolveDynamicBody(TPL_CANDIDATE_UPDATED, null, DEFAULT_CANDIDATE_UPDATED, new Map<String, String>{
                    'candidateName'  => acc.Name,
                    'link'           => link,
                    'updatedFields'  => changedSummary,
                    'actionSummary'  => actionSummary,
                    'completionNote' => completionNote
                });
            } else {
                msg = '*' + acc.Name + '* already has those exact details saved: ' + link
                    + '\n\nSend a corrected Email, Phone number, or LinkedIn URL anytime if you meant to change something.';
            }
            sendWhatsAppSafe(msg, replyTo);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'WhatsAppWebhook', 'updateMissingCandidateFields');
            sendWhatsAppSafe('Could not update candidate details: ' + e.getMessage(), replyTo);
        }
    }

    private static void completePendingResumeContact(
        Service__c svc,
        String email,
        String phone,
        String linkedIn,
        String replyTo
    ) {
        if (svc.Status__c != IntakeProcessor.STATUS_NEEDS_REVIEW || String.isBlank(svc.AI_Response__c)) {
            if (String.isBlank(svc.AI_Response__c)) {
                sendWhatsAppSafe('The original resume data could not be loaded. Please send the resume file again.', replyTo);
            }
            return;
        }
        ContentVersion file = IntakeProcessor.latestFile(svc.Id);
        Id docIdToLink = file == null
            ? null
            : (IntakeProcessor.isTextCopy(file)
                ? IntakeProcessor.originalDocumentId(svc.Id, file.ContentDocumentId)
                : file.ContentDocumentId);

        String patched = CandidateCreationController.withContact(svc.AI_Response__c, email, phone, linkedIn);
        Savepoint sp = Database.setSavepoint();
        try {
            CandidateCreationController.Result r = CandidateCreationController.process(patched, docIdToLink, svc.Id, true);
            svc.Account__c = r.primaryAccountId;
            svc.Status__c = 'Completed';
            svc.AI_Response__c = patched.left(131000);
            svc.Status_Message__c = ('Contact details added via WhatsApp. ' + (r.summary == null ? '' : r.summary)).left(32000);
            update svc;

            Set<Id> people = new Set<Id>();
            for (Account a : r.accounts) if (a.Id != null) people.add(a.Id);
            if (r.primaryAccountId != null) people.add(r.primaryAccountId);
            JobMatchJob.enqueueCandidates(people);
        } catch (IntakeProcessor.DuplicateException dup) {
            Database.rollback(sp);
            svc.Account__c = dup.accountId;
            svc.Status__c = 'Duplicate';
            svc.AI_Response__c = patched.left(131000);
            svc.Status_Message__c = dup.getMessage();
            update svc;
        } catch (IntakeProcessor.NeedsReviewException nr) {
            Database.rollback(sp);
            sendInteractivePromptSafe('Please send a valid Email, Phone number, or LinkedIn URL.', cancelButtonJson(), replyTo);
        } catch (IntakeProcessor.RejectException rej) {
            Database.rollback(sp);
            svc.Status__c = 'Rejected';
            svc.Status_Message__c = rej.getMessage();
            update svc;
        } catch (Exception e) {
            Database.rollback(sp);
            UtilityClass.createElog(e, 'WhatsAppWebhook', 'completePendingResumeContact');
            sendWhatsAppSafe('Could not save the candidate: ' + e.getMessage(), replyTo);
        }
    }

    private static void completePendingJdCompany(
        Service__c svc,
        String client,
        String replyTo,
        String digits,
        WhatsApp_Chat_Session__c sess
    ) {
        if (svc.Status__c != IntakeProcessor.STATUS_NEEDS_REVIEW || String.isBlank(svc.AI_Response__c)) {
            if (String.isBlank(svc.AI_Response__c)) {
                sendWhatsAppSafe('The original Job Description data could not be loaded. Please send the file again.', replyTo);
            }
            return;
        }

        svc.Client_Name__c = client;
        update svc;

        Savepoint sp = Database.setSavepoint();
        try {
            JobDescriptionCreationController.Result r = JobDescriptionCreationController.process(svc.AI_Response__c, svc.Id, true);
            svc.Account__c = r.accountId;
            svc.Opportunity__c = r.opportunityId;
            svc.Job_Description__c = r.jobDescriptionId;
            svc.Detected_Type__c = IntakeController.TYPE_JD;
            svc.Status__c = 'Completed';
            svc.Status_Message__c = ('Client name "' + client + '" added via WhatsApp. ' + (r.summary == null ? '' : r.summary)).left(32000);
            update svc;
        } catch (IntakeProcessor.PossibleDuplicateJdException pd) {
            Database.rollback(sp);
            svc.Account__c = pd.accountId;
            svc.Opportunity__c = pd.opportunityId;
            svc.Status_Message__c = pd.getMessage();
            update svc;
            if (digits != null) {
                Database.upsert(updatedSession(
                    sess, digits, null, String.valueOf(svc.Id), STEP_JD_DECISION,
                    Datetime.now().addHours(2), sess != null ? sess.Last_Welcomed_At__c : null
                ), WhatsApp_Chat_Session__c.Fields.Phone_Digits__c, false);
            }
            sendInteractivePromptSafe(
                pd.getMessage() + '\n\nWould you like to update the existing Job Description or create a new one?',
                jdDecisionButtonsJson(), replyTo);
        } catch (IntakeProcessor.RejectException rej) {
            Database.rollback(sp);
            svc.Status__c = 'Rejected';
            svc.Status_Message__c = rej.getMessage();
            update svc;
        } catch (Exception e) {
            Database.rollback(sp);
            UtilityClass.createElog(e, 'WhatsAppWebhook', 'completePendingJdCompany');
            sendWhatsAppSafe('Could not save the Job Description: ' + e.getMessage(), replyTo);
        }
    }

    private static void completePendingJdDecision(
        Service__c svc,
        Boolean useExisting,
        String replyTo,
        String digits,
        WhatsApp_Chat_Session__c sess
    ) {
        if (svc == null || svc.Status__c != IntakeProcessor.STATUS_NEEDS_REVIEW || String.isBlank(svc.AI_Response__c)) {
            if (digits != null) {
                Database.upsert(updatedSession(
                    sess, digits, null, null, null, null, sess != null ? sess.Last_Welcomed_At__c : null
                ), WhatsApp_Chat_Session__c.Fields.Phone_Digits__c, false);
            }
            sendWhatsAppSafe('That Job Description prompt is no longer waiting for a choice. Type *Hi* anytime to start again.', replyTo);
            return;
        }
        String decision = useExisting ? JobDescriptionCreationController.DECISION_EXISTING : JobDescriptionCreationController.DECISION_NEW;
        Savepoint sp = Database.setSavepoint();
        try {
            JobDescriptionCreationController.Result r = JobDescriptionCreationController.process(svc.AI_Response__c, svc.Id, true, decision);
            svc.Account__c = r.accountId;
            svc.Opportunity__c = r.opportunityId;
            svc.Job_Description__c = r.jobDescriptionId;
            svc.Detected_Type__c = IntakeController.TYPE_JD;
            svc.Status__c = 'Completed';
            svc.Status_Message__c = ((useExisting ? 'Updated existing Opportunity via WhatsApp. ' : 'Created new Opportunity via WhatsApp. ')
                + (r.summary == null ? '' : r.summary)).left(32000);
            update svc;
        } catch (IntakeProcessor.RejectException rej) {
            Database.rollback(sp);
            svc.Status__c = 'Rejected';
            svc.Status_Message__c = rej.getMessage();
            update svc;
        } catch (Exception e) {
            Database.rollback(sp);
            UtilityClass.createElog(e, 'WhatsAppWebhook', 'completePendingJdDecision');
            sendWhatsAppSafe('Could not complete Job Description: ' + e.getMessage(), replyTo);
        }
    }

    /** Extracts Email, LinkedIn URL, and Phone cleanly from free-form consecutive WhatsApp replies. */
    @TestVisible
    private static Map<String, String> parseFollowUpContact(String rawText) {
        Map<String, String> res = new Map<String, String>{ 'email' => null, 'phone' => null, 'linkedIn' => null };
        if (String.isBlank(rawText)) return res;
        String work = rawText.trim();

        Matcher em = Pattern.compile('(?i)[a-z0-9._%+\\-]+@[a-z0-9.\\-]+\\.[a-z]{2,}').matcher(work);
        if (em.find()) {
            String candidateEmail = AiJson.normalizeEmail(em.group(0));
            if (candidateEmail != null) {
                res.put('email', candidateEmail);
                work = work.replace(em.group(0), ' ');
            }
        }

        Matcher lm = Pattern.compile('(?i)(?:https?://)?(?:[a-z0-9-]+\\.)?linkedin\\.com/in/[^\\s,;>]+').matcher(work);
        if (lm.find()) {
            String validLi = AiJson.validatePersonalLinkedIn(lm.group(0));
            if (validLi != null) {
                res.put('linkedIn', validLi);
            }
            work = work.replace(lm.group(0), ' ');
        }

        Matcher pm = Pattern.compile('(?:\\+?\\d[\\d\\s().-]{6,}\\d)').matcher(work);
        while (pm.find()) {
            String rawPhone = pm.group(0).trim();
            if (AiJson.digitsOnly(rawPhone) != null) {
                res.put('phone', rawPhone);
                break;
            }
        }
        return res;
    }

    private static String parseCompanyName(String rawText) {
        if (String.isBlank(rawText)) return null;
        String cleaned = rawText.normalizeSpace();
        cleaned = cleaned.replaceFirst('(?i)^(?:client|company)(?:\\s+name)?\\s*[:\\-]\\s*', '').trim();
        return cleaned.left(255);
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
        String title = resolveDynamicBody(TPL_WELCOME_TITLE, ws?.Welcome_Title_Text__c, DEFAULT_WELCOME_TITLE, null);
        String bodyPrompt = resolveDynamicBody(TPL_WELCOME_BODY, ws?.Welcome_Body_Text__c, DEFAULT_WELCOME_BODY, new Map<String, String>{
            '0' => senderName, 'senderName' => senderName
        });
        wn.bodyText = '*' + title + '*\n\n' + bodyPrompt;
        wn.footerText = null;
        wn.logoUrl = resolveWelcomeLogoUrl(ws);
        wn.greetingImageUrl = includeGreetingImg ? resolveWelcomeGreetingUrl(ws) : null;
        wn.buttonsJson = resolveDynamicButtons(TPL_WELCOME_BODY, welcomeButtonsJson());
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

    private static String cancelButtonJson() {
        return JSON.serialize(new List<Map<String, String>>{
            new Map<String, String>{ 'id' => BTN_CANCEL, 'title' => 'Cancel' }
        });
    }

    public static String doneButtonJson() {
        return resolveDynamicButtons(TPL_MISSING_FIELDS, JSON.serialize(new List<Map<String, String>>{
            new Map<String, String>{ 'id' => BTN_DONE, 'title' => 'Done' }
        }));
    }

    public static String confirmDeleteButtonsJson() {
        return resolveDynamicButtons(TPL_DELETE_CONFIRM, JSON.serialize(new List<Map<String, String>>{
            new Map<String, String>{ 'id' => BTN_CONFIRM_DELETE, 'title' => 'Confirm Delete' },
            new Map<String, String>{ 'id' => BTN_CANCEL, 'title' => 'Cancel' }
        }));
    }

    public static String voiceConfirmButtonsJson() {
        return JSON.serialize(new List<Map<String, String>>{
            new Map<String, String>{ 'id' => BTN_VOICE_CONFIRM, 'title' => 'Confirm' },
            new Map<String, String>{ 'id' => BTN_CANCEL, 'title' => 'Cancel' }
        });
    }

    private static String jdDecisionButtonsJson() {
        return JSON.serialize(new List<Map<String, String>>{
            new Map<String, String>{ 'id' => BTN_JD_EXISTING, 'title' => 'Use Existing' },
            new Map<String, String>{ 'id' => BTN_JD_NEW, 'title' => 'Create New' },
            new Map<String, String>{ 'id' => BTN_CANCEL, 'title' => 'Cancel' }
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
        for (ReplyNotice rn : collected.textReplies) {
            sendWhatsAppSafe(rn.body, rn.toPhone);
        }
    }

    private static Map<String, WhatsApp_Reply_Template__c> activeTemplatesByKey() {
        if (cachedTemplatesByKey != null) return cachedTemplatesByKey;
        Map<String, WhatsApp_Reply_Template__c> byKey = new Map<String, WhatsApp_Reply_Template__c>();
        try {
            for (WhatsApp_Reply_Template__c t : [
                SELECT Id, Name, Event_Key__c, Body_Text__c, Buttons_JSON__c, Is_Active__c
                FROM WhatsApp_Reply_Template__c
                WHERE Is_Active__c = true
                ORDER BY LastModifiedDate DESC
            ]) {
                if (String.isNotBlank(t.Event_Key__c) && !byKey.containsKey(t.Event_Key__c)) {
                    byKey.put(t.Event_Key__c, t);
                }
            }
        } catch (Exception ignore) {}
        cachedTemplatesByKey = byKey;
        return cachedTemplatesByKey;
    }

    private static String renderTokens(String templateText, Map<String, String> tokens) {
        if (templateText == null) return '';
        String result = templateText;
        if (tokens != null) {
            for (String key : tokens.keySet()) {
                String val = tokens.get(key);
                result = result.replace('{' + key + '}', val == null ? '' : val);
            }
        }
        return result;
    }

    public static String resolveDynamicBody(String eventKey, String customSettingVal, String builtIn, Map<String, String> tokens) {
        WhatsApp_Reply_Template__c activeTpl = activeTemplatesByKey().get(eventKey);
        String raw = (activeTpl != null && String.isNotBlank(activeTpl.Body_Text__c))
            ? activeTpl.Body_Text__c.trim()
            : resolveWording(customSettingVal, builtIn);
        return renderTokens(raw, tokens);
    }

    public static String resolveDynamicButtons(String eventKey, String defaultButtonsJson) {
        WhatsApp_Reply_Template__c activeTpl = activeTemplatesByKey().get(eventKey);
        if (activeTpl == null || String.isBlank(activeTpl.Buttons_JSON__c)) {
            return defaultButtonsJson;
        }
        try {
            List<Object> parsed = (List<Object>) JSON.deserializeUntyped(activeTpl.Buttons_JSON__c);
            List<Map<String, String>> cleaned = new List<Map<String, String>>();
            for (Object item : parsed) {
                if (!(item instanceof Map<String, Object>)) continue;
                Map<String, Object> m = (Map<String, Object>) item;
                String idVal = m.get('id') == null ? null : String.valueOf(m.get('id')).trim();
                String titleVal = m.get('title') == null ? null : String.valueOf(m.get('title')).trim();
                if (String.isNotBlank(idVal) && String.isNotBlank(titleVal)) {
                    cleaned.add(new Map<String, String>{ 'id' => idVal.left(256), 'title' => titleVal.left(20) });
                }
            }
            if (!cleaned.isEmpty()) return JSON.serialize(cleaned);
        } catch (Exception ignore) {}
        return defaultButtonsJson;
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

    private static WhatsApp_Intake_Event__e buildFollowUpEvent(Id serviceId, String action, Map<String, Object> payload) {
        return new WhatsApp_Intake_Event__e(
            Service_Id__c = String.valueOf(serviceId),
            Action__c     = action,
            Payload__c    = JSON.serialize(payload).left(32000)
        );
    }

    private static void publishIntakeEvents(List<WhatsApp_Intake_Event__e> events, String methodTag) {
        List<Database.SaveResult> pubResults = EventBus.publish(events);
        for (Database.SaveResult sr : pubResults) {
            if (!sr.isSuccess()) {
                String errMsg = sr.getErrors().isEmpty() ? 'Unknown Platform Event error' : sr.getErrors()[0].getMessage();
                UtilityClass.createElog(new DmlException(errMsg), 'WhatsAppWebhook', methodTag);
            }
        }
    }

    private static void sendInteractivePromptSafe(String bodyText, String buttonsJson, String toPhone) {
        if (String.isBlank(bodyText) || String.isBlank(toPhone)) return;
        if (System.isFuture() || System.isBatch() || Limits.getFutureCalls() >= Limits.getLimitFutureCalls()) {
            return;
        }
        WhatsAppUtils.sendInteractivePrompt(bodyText, buttonsJson, toPhone);
    }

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
        String whatsAppSecret = WhatsAppUtils.resolveAppSecret();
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