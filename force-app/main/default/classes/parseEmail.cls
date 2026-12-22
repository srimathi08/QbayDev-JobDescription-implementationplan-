/**
 * Inbound Email Service handler (Email Service "Service") for Candidate Matching email ingestion.
 *
 * Keeps the handler thin and safe: it only saves the email as intake records (one Service__c per
 * document, with its file) and returns. Identifying resume vs JD and creating candidates /
 * opportunities happens asynchronously in the shared pipeline:
 *   parseEmail (save) -> IntakeRouter (identify) -> IntakeProcessor (create)
 *
 * - Each usable attachment (PDF / DOCX by default) becomes its own Service__c with its file.
 * - Files inside forwarded emails (.eml attached to the email) are read as well.
 * - Signature logos, inline images, calendar invites and similar noise are ignored.
 * - Unsupported files (.doc, .msg, .xlsx, .txt, attached images, oversize files ...) get a Rejected Service__c that says why.
 * - The same file attached twice in one email is processed once.
 * - An email with no usable attachment but a long text (JD or resume pasted in the mail)
 *   is turned into a PDF of the text and processed like an attachment.
 * - An email WITH attachments and a long text: the text is also checked, but only as a job description.
 * - The files of one email are processed one after another (no parallel duplicates).
 * - The same email delivered twice (same Message-Id) is ignored the second time.
 * - Optional acknowledgement email to internal senders (OFF by default) and optional failure alert.
 *   The acknowledgement is a short, branded reply in the sender's thread (Intake_Branding__mdt, Intake_Ack_* labels),
 *   marked as sent only when Salesforce accepted it; a reply to it with nothing attached is ignored.
 *
 * Email only: nothing here changes how WhatsApp or Qbay Home uploads work.
 * extensionOf() and bodyAsPdf() are also used by WhatsAppWebhook and keep their behaviour.
 */
global without sharing class parseEmail implements Messaging.InboundEmailHandler {

    global Messaging.InboundEmailResult handleInboundEmail(
        Messaging.InboundEmail email,
        Messaging.InboundEnvelope envelope
    ) {
        Messaging.InboundEmailResult result = new Messaging.InboundEmailResult();
        Savepoint sp = Database.setSavepoint();
        try {
            receive(email, envelope);
            // No message on success: Salesforce would send it to the sender as an extra reply.
            // The sender gets the real acknowledgement (per-file results) instead.
            result.success = true;
        } catch (Exception e) {
            // all or nothing: no half-saved email records
            Database.rollback(sp);
            // The technical error stays inside Salesforce (Error_Log__c); the sender only gets a reference
            String ref = errorReference();
            UtilityClass.createElog(e, 'parseEmail', 'handleInboundEmail [ref ' + ref + ']');
            // success = false makes Salesforce reply to the sender with this message
            result.success = false;
            result.message = 'Your email could not be saved in Salesforce, so nothing was processed. '
                + 'Please send it again. If it fails again, contact the Salesforce support team and quote reference ' + ref + '.';
        }
        return result;
    }

    // =====================================================================
    // Saving the email as intake records
    // =====================================================================

    public static final String CHANNEL = 'Email';
    public static final String STATUS_NEW = IntakeRouter.STATUS_NEW;
    public static final String STATUS_REJECTED = 'Rejected';
    public static final Set<String> FINAL_STATUSES = IntakeRouter.FINAL_STATUSES;

    /** Name prefix of the record made from the email text when the email also has files (checked as a JD only). */
    public static final String BODY_WITH_FILES_PREFIX = 'Email text - ';
    /** Upload_Batch__c prefix for email records: the files of one email are processed one after another. */
    public static final String BATCH_PREFIX = 'EM-';

    private static final Set<String> IMAGE_EXTENSIONS = new Set<String>{ 'png', 'jpg', 'jpeg', 'gif', 'bmp', 'tif', 'tiff', 'webp', 'heic', 'emz', 'wmz' };
    private static final Set<String> NOISE_EXTENSIONS = new Set<String>{ 'p7s', 'p7m', 'vcf', 'ics', 'htm', 'html', 'txt', 'css', 'xml' };
    /** Common document types: when the file name ends in one of these, the name decides the type. */
    private static final Set<String> DOCUMENT_EXTENSIONS = new Set<String>{
        'pdf', 'docx', 'doc', 'rtf', 'odt', 'pages', 'xlsx', 'xls', 'csv', 'pptx', 'ppt', 'zip', 'rar', '7z', 'msg', 'eml'
    };
    private static final Integer MAX_EMAIL_FIELD = 80;
    /**
     * Images at least this big that are not inline are treated as a scanned document (rejected with a message), not as a logo.
     * Intake Setting "Scanned Image Min KB" (default 150); tests may set this override (null = use the setting).
     */
    @TestVisible private static Integer scannedImageMinBytes;
    /**
     * Forwarded emails (.eml) larger than this are not opened (heap safety); the sender is asked to attach the files directly.
     * Intake Setting "Forwarded Email Max MB" (default 6); tests may set this override (null = use the setting).
     */
    @TestVisible private static Integer forwardedEmailMaxBytes;
    private static final Integer MAX_FORWARD_DEPTH = 3;
    private static final Integer MAX_MIME_DEPTH = 12;

    public class Outcome {
        public Boolean duplicateEmail = false;
        public Boolean blockedSender = false;
        /** A reply to one of our acknowledgements with nothing new attached: nothing saved, no reply. */
        public Boolean acknowledgementReply = false;
        public List<Id> queued = new List<Id>();
        public List<Id> rejected = new List<Id>();
        public List<String> ignored = new List<String>();
    }

    /** One document taken from the email (an attachment, a file inside a forwarded email, or the text). */
    private class Item {
        String fileName;
        Blob data;
        String rejectReason;
        String checksum;        // set for the email text, whose PDF bytes change on every conversion
        String requestedType;   // 'Job Description' for the text of an email that also has files
        Item(String fileName, Blob data, String rejectReason) {
            this.fileName = fileName;
            this.data = data;
            this.rejectReason = rejectReason;
        }
    }

    public class IntakeException extends Exception {}
    @TestVisible private static Boolean forceErrorInTest = false;

    public static Outcome receive(Messaging.InboundEmail email, Messaging.InboundEnvelope envelope) {
        if (Test.isRunningTest() && forceErrorInTest) throw new IntakeException('Forced test error');
        IntakeRouter.Settings cfg = IntakeRouter.getSettings();
        Outcome out = new Outcome();

        String fromAddress = String.isNotBlank(email.fromAddress) ? email.fromAddress
            : (envelope != null ? envelope.fromAddress : null);

        // Two-way Chatter <-> Candidate Email reply routing ([Ref:<FeedItemId>])
        // Checked before internal sender gating so external Candidates can reply to Chatter posts.
        if (ChatterEmailBridge.handleInboundReply(email, fromAddress)) {
            out.acknowledgementReply = true;
            return out;
        }

        // Internal channel: only active Salesforce users may create records by email.
        // Anyone else is ignored quietly (no records, no reply) and logged.
        if (senderCheckApplies(cfg) && !isActiveInternalUser(fromAddress)) {
            out.blockedSender = true;
            UtilityClass.createElog(new IntakeException('Email from ' + (fromAddress == null ? 'unknown sender' : fromAddress)
                + ' (subject: ' + (email.subject == null ? '' : email.subject.left(80)) + ') was ignored: '
                + 'the sender is not an active Salesforce user.'), 'parseEmail', 'senderCheck');
            // 22-12-2026 (QA CM-UPL-031 / NEW-03): also a Rejected row in the Intake inbox, so recruiters can see it
            logBlockedSender(email, fromAddress);
            return out;
        }

        String subject = email.subject;
        String body = bodyOf(email);
        String emailKey = emailKeyOf(email, fromAddress, subject, body);

        // Same email delivered again (mail server retry): already handled
        if ([SELECT COUNT() FROM Service__c WHERE Email_Message_Key__c = :emailKey] > 0) {
            out.duplicateEmail = true;
            return out;
        }

        // ---------- 1. Pick the documents (attachments and files inside forwarded emails) ----------
        Collector c = new Collector(cfg, out);
        if (email.binaryAttachments != null) {
            for (Messaging.InboundEmail.BinaryAttachment att : email.binaryAttachments) {
                c.addFile(att.fileName, att.mimeTypeSubType, att.body, isInlineImage(att), dispositionOf(att).startsWith('attachment'), 0);
            }
        }
        if (email.textAttachments != null) {
            for (Messaging.InboundEmail.TextAttachment att : email.textAttachments) {
                c.addText(att.fileName, att.mimeTypeSubType, att.body, 0);
            }
        }
        List<Item> items = c.items;

        // ---------- 2. The email text (own text + text of forwarded emails) ----------
        // A reply carries the earlier conversation below it: only the new text is read
        String text = documentText(withoutQuotedHistory(body, subject), c.forwardedTexts);
        String title = safeFileName(('Email - ' + (String.isBlank(subject) ? 'no subject' : subject.trim())).left(70));
        // A reply that quotes one of our acknowledgements: its text is never a new resume or JD
        Boolean ackReply = isAcknowledgementReply(body);
        if (c.usable == 0) {
            // No usable file: the text itself may be the JD / resume
            if (!ackReply && text.length() >= cfg.minBodyLength) {
                items.add(textItem(title, subject, text, null));
            } else if (items.isEmpty() && ackReply) {
                // nothing new was sent (e.g. "thanks" in reply to the acknowledgement): save nothing, send nothing
                out.acknowledgementReply = true;
                return out;
            } else if (items.isEmpty()) {
                items.add(new Item(String.isBlank(subject) ? 'Email with no attachment' : subject, null,
                    'No resume or job description was found: the email has no PDF or DOCX attachment and its text is too short '
                    + 'to be a job description or a resume.'
                    + (out.ignored.isEmpty() ? '' : ' Ignored attachments: ' + String.join(out.ignored, ', ').left(1000) + '.')
                    + ' Nothing was created.'));
            }
        } else if (!ackReply && cfg.minBodyLengthWithFiles > 0 && text.length() >= cfg.minBodyLengthWithFiles
                && c.usable < cfg.maxFilesPerEmail) {
            // Files attached AND a long text: the text may be a JD (for the attached resumes). Checked as a JD only.
            String withFilesTitle = safeFileName((BODY_WITH_FILES_PREFIX + (String.isBlank(subject) ? 'no subject' : subject.trim())).left(70));
            items.add(textItem(withFilesTitle, subject, text, IntakeController.TYPE_JD));
        }

        // ---------- 3. Save one Service__c per document, with its file ----------
        List<Service__c> services = new List<Service__c>();
        String safeFrom = validEmailOrNull(fromAddress);
        String batch = (BATCH_PREFIX + emailKey).left(64);
        // Message-ID of the sender's email: the acknowledgement replies in the same conversation
        String messageId = String.isBlank(email.messageId) ? null : email.messageId.trim().left(255);
        // 18-12-2026 Anantha: the intake row belongs to the sender, like WhatsApp and Upload. Same lookup as the
        // candidate/job owner (active user with the sender's email); otherwise the email service user, as before.
        Id ownerId = JobDescriptionCreationController.resolveOwner(new Service__c(EmailFrom__c = safeFrom));
        for (Integer i = 0; i < items.size(); i++) {
            Item it = items[i];
            Boolean rejected = it.rejectReason != null;
            services.add(new Service__c(
                Name = it.fileName.left(80),
                OwnerId = ownerId,
                Source_Channel__c = CHANNEL,
                EmailFrom__c = safeFrom,
                Email_Subject__c = subject == null ? null : subject.left(32000),
                Email_Body__c = body == null ? null : body.left(131000),
                Email_Message_Key__c = emailKey,
                Email_Message_Id__c = messageId,
                Request_Key__c = ('E' + sha256(emailKey + '|' + i)).left(64),
                Upload_Batch__c = batch,
                Retry_Count__c = 0,
                Requested_Type__c = rejected ? null : it.requestedType,
                Status__c = rejected ? STATUS_REJECTED : STATUS_NEW,
                Detected_Type__c = rejected ? 'Other' : null,
                Status_Message__c = rejected ? it.rejectReason
                    : ('Received by email from ' + (fromAddress == null ? 'unknown sender' : fromAddress)
                        + (it.requestedType == null ? '. Waiting to identify whether it is a resume or a job description.'
                            : '. The email text will be checked for a job description.'))
            ));
        }
        insert services;

        List<ContentVersion> versions = new List<ContentVersion>();
        Map<Integer, Integer> versionIndexByItem = new Map<Integer, Integer>();
        for (Integer i = 0; i < items.size(); i++) {
            if (items[i].data == null) continue;
            versionIndexByItem.put(i, versions.size());
            versions.add(new ContentVersion(
                Title = items[i].fileName.contains('.') ? items[i].fileName.substringBeforeLast('.').left(255) : items[i].fileName.left(255),
                PathOnClient = items[i].fileName,
                VersionData = items[i].data,
                FirstPublishLocationId = services[i].Id
            ));
        }
        if (!versions.isEmpty()) {
            insert versions;
            Map<Id, ContentVersion> saved = new Map<Id, ContentVersion>([
                SELECT Id, Checksum FROM ContentVersion WHERE Id IN :versions
            ]);
            for (Integer i : versionIndexByItem.keySet()) {
                services[i].File_Checksum__c = items[i].checksum != null
                    ? items[i].checksum
                    : saved.get(versions[versionIndexByItem.get(i)].Id).Checksum;
            }
            update services;
        }

        // ---------- 4. Start processing (asynchronous, one file after another) ----------
        for (Service__c s : services) {
            if (s.Status__c == STATUS_REJECTED) {
                out.rejected.add(s.Id);
                continue;
            }
            out.queued.add(s.Id);
        }
        if (cfg.enabled && !out.queued.isEmpty()) IntakeRouter.startEmailChain(out.queued[0]);

        // Nothing to process (every file rejected): the acknowledgement can go now
        if (out.queued.isEmpty() && cfg.sendAcknowledgement) {
            try {
                notifyGroups(new Set<String>{ emailKey });
            } catch (Exception e) {
                UtilityClass.createElog(e, 'parseEmail', 'acknowledgeRejected');
            }
        }
        return out;
    }

    /** Tests run with the sender check off unless a test turns it on (the org setting is on). */
    @TestVisible private static Boolean senderCheckInTests = false;

    /** At most this many "sender not allowed" rows a day, so a burst of spam cannot fill the inbox. */
    @TestVisible static Integer maxBlockedRowsPerDay = 50;
    public static final String BLOCKED_SENDER_NOTE = 'sender not allowed';
    /** Request key of those rows (filterable, unlike the status message). */
    static final String BLOCKED_KEY_PREFIX = 'XS-';

    /**
     * A Rejected Service__c (no files, no reply) for an email from someone who may not send resumes or JDs.
     * Marked as acknowledged so no reply is ever sent to the outside sender. Never throws.
     */
    @TestVisible
    private static void logBlockedSender(Messaging.InboundEmail email, String fromAddress) {
        try {
            String subject = email.subject;
            String key = emailKeyOf(email, fromAddress, subject, bodyOf(email));
            if ([SELECT COUNT() FROM Service__c WHERE Email_Message_Key__c = :key] > 0) return;
            if ([SELECT COUNT() FROM Service__c WHERE Source_Channel__c = :CHANNEL AND CreatedDate = TODAY
                    AND Request_Key__c LIKE :(BLOCKED_KEY_PREFIX + '%')] >= maxBlockedRowsPerDay) return;
            String who = String.isBlank(fromAddress) ? 'an unknown sender' : fromAddress;
            Integer files = (email.binaryAttachments == null ? 0 : email.binaryAttachments.size())
                + (email.textAttachments == null ? 0 : email.textAttachments.size());
            insert new Service__c(
                Name = (String.isBlank(subject) ? 'Email from ' + who : subject.trim()).left(80),
                Source_Channel__c = CHANNEL,
                EmailFrom__c = validEmailOrNull(fromAddress),
                Email_Subject__c = subject == null ? null : subject.left(32000),
                Email_Message_Key__c = key,
                Request_Key__c = (BLOCKED_KEY_PREFIX + sha256(key)).left(64),
                Retry_Count__c = 0,
                Status__c = STATUS_REJECTED,
                Detected_Type__c = 'Other',
                Acknowledged__c = true,
                Status_Message__c = 'Rejected (' + BLOCKED_SENDER_NOTE + '): ' + who + ' is not an active Salesforce user, so the email'
                    + (files > 0 ? ' and its ' + files + (files == 1 ? ' attachment were' : ' attachments were') : ' was')
                    + ' not processed and no reply was sent. Nothing was created.'
            );
        } catch (Exception e) {
            UtilityClass.createElog(e, 'parseEmail', 'logBlockedSender');
        }
    }

    private static Boolean senderCheckApplies(IntakeRouter.Settings cfg) {
        if (!cfg.restrictEmailToInternal) return false;
        return !Test.isRunningTest() || senderCheckInTests;
    }

    /** True when the address is the email of an active internal (standard) Salesforce user. */
    @TestVisible
    private static Boolean isActiveInternalUser(String address) {
        if (String.isBlank(address)) return false;
        String a = address.trim();
        return [SELECT COUNT() FROM User WHERE IsActive = true AND UserType = 'Standard' AND Email = :a] > 0;
    }

    private static Item textItem(String title, String subject, String text, String requestedType) {
        Blob pdf = bodyAsPdf(subject, text);
        Item it = pdf != null
            ? new Item(title + '.pdf', pdf, null)
            : new Item(title + '.txt', Blob.valueOf(text), null);
        // Same text sent again = same checksum, so the duplicate check works for text emails too
        it.checksum = textChecksum(text);
        it.requestedType = requestedType;
        return it;
    }

    /** The email's own text, followed by the text of any forwarded emails. */
    /** Lines where a mail program starts the quoted earlier conversation (Outlook, Gmail and most others). */
    private static final List<Pattern> QUOTED_HISTORY_STARTS = new List<Pattern>{
        Pattern.compile('(?im)^[ \\t]*-{2,}[ \\t]*Original Message[ \\t]*-{2,}'),
        Pattern.compile('(?m)^[ \\t]*_{10,}[ \\t]*\\r?$'),
        Pattern.compile('(?im)^[ \\t]*\\*?From:\\*?[ \\t][^\\n]{0,300}(?:\\n[ \\t]*|[ \\t])\\*?(?:Sent|Date):'),
        Pattern.compile('(?im)^[ \\t]*On[ \\t][^\\n]{0,300}(?:\\n[^\\n]{0,300})?\\swrote:[ \\t]*\\r?$')
    };

    /**
     * The new text of a reply, without the earlier conversation the mail program quotes below it,
     * so an old JD or resume in the thread is not read again. Only replies (subject "RE: ...") are cut:
     * in a forward the forwarded part is usually the JD itself, so forwards and new emails are kept whole.
     */
    @TestVisible
    private static String withoutQuotedHistory(String body, String subject) {
        if (String.isBlank(body) || subject == null || !Pattern.matches('(?is)\\s*re\\s*:.*', subject)) return body;
        try {
            Integer cut = -1;
            for (Pattern p : QUOTED_HISTORY_STARTS) {
                Matcher m = p.matcher(body);
                if (m.find() && (cut < 0 || m.start() < cut)) cut = m.start();
            }
            return cut < 0 ? body : body.substring(0, cut).trim();
        } catch (Exception e) {
            // very large or unusual text: keep the whole text, as before
            return body;
        }
    }

    private static String documentText(String body, List<String> forwardedTexts) {
        List<String> parts = new List<String>();
        if (String.isNotBlank(body)) parts.add(body.trim());
        for (String t : forwardedTexts) {
            if (String.isNotBlank(t)) parts.add(t.trim());
        }
        return String.join(parts, '\n\n---------- Forwarded message ----------\n\n');
    }

    // =====================================================================
    // Collecting files (attachments and files inside forwarded emails)
    // =====================================================================

    private class Collector {
        IntakeRouter.Settings cfg;
        Outcome out;
        List<Item> items = new List<Item>();
        Integer usable = 0;
        Set<String> seenFiles = new Set<String>();
        List<String> forwardedTexts = new List<String>();

        Collector(IntakeRouter.Settings cfg, Outcome out) {
            this.cfg = cfg;
            this.out = out;
        }

        /** attached = the mail program marked the file as a real attachment (Content-Disposition: attachment). */
        void addFile(String rawName, String mime, Blob data, Boolean inline, Boolean attached, Integer forwardDepth) {
            String name = String.isBlank(rawName) ? 'attachment' : rawName.trim();
            String ext = emailFileType(name, mime);
            if (data == null || data.size() == 0) {
                out.ignored.add(name + ' (empty)');
                return;
            }
            if (ext == 'eml' || isEmailMime(mime)) {
                addForwardedEmail(name, data, forwardDepth);
                return;
            }
            // 22-12-2026 Anantha (DEF-03): a .txt the sender attached is rejected below with a message, not ignored
            if (inline || (NOISE_EXTENSIONS.contains(ext) && !isSenderTextFile(name))) {
                out.ignored.add(name);
                return;
            }
            // The same file attached twice in one email is processed once
            // (two copies would otherwise both create records)
            String fileHash = EncodingUtil.convertToHex(Crypto.generateDigest('MD5', data));
            if (seenFiles.contains(fileHash)) {
                out.ignored.add(name + ' (same file attached twice)');
                return;
            }
            seenFiles.add(fileHash);
            // "CV - J.Smith" sent as a PDF is saved as "CV - J.Smith.pdf" so the file type is kept
            if (ext != '' && !name.toLowerCase().endsWith('.' + ext)) name = name + '.' + ext;

            if (IMAGE_EXTENSIONS.contains(ext)) {
                // small images are logos / signatures; a big one is usually a photographed or scanned document.
                // 22-12-2026 Anantha (DEF-03): an image sent as a real attachment is rejected at any size,
                // unless its name was made up by the mail program (image001.png = a signature logo)
                Integer minImageBytes = scannedImageMinBytes != null ? scannedImageMinBytes : cfg.scannedImageMinKb * 1024;
                Boolean realAttachment = attached && !isAutoImageName(name);
                if (!realAttachment && data.size() < minImageBytes) {
                    out.ignored.add(name);
                } else {
                    items.add(new Item(name, data, '"' + name + '" is an image. Images (for example a photo or scan of a resume) '
                        + 'cannot be read. Please send the resume or job description as a PDF or DOCX file. Nothing was created.'));
                }
                return;
            }
            Long limitBytes = cfg.maxEmailFileMb == null || cfg.maxEmailFileMb <= 0 ? null : cfg.maxEmailFileMb * 1048576L;
            if (limitBytes != null && data.size() > limitBytes) {
                items.add(new Item(name, null, '"' + name + '" is larger than ' + cfg.maxEmailFileMb + ' MB and was not processed. '
                    + 'Please send a smaller file (for example a PDF without scanned pages). Nothing was created.'));
                return;
            }
            if (cfg.allowedExtensions.contains(ext)) {
                if (usable >= cfg.maxFilesPerEmail) {
                    items.add(new Item(name, data, '"' + name + '" was not processed: an email can carry at most '
                        + cfg.maxFilesPerEmail + ' files. Please send the remaining files in another email.'));
                } else {
                    items.add(new Item(name, data, null));
                    usable++;
                }
            } else if (ext == 'doc') {
                items.add(new Item(name, data, '"' + name + '" is in the old Word format (.doc), which cannot be read. '
                    + 'Please save it as PDF or DOCX and send it again. Nothing was created.'));
            } else if (ext == 'msg') {
                items.add(new Item(name, data, '"' + name + '" is an Outlook item (.msg), which cannot be read. '
                    + 'Please forward the email normally, or attach the resume or job description files directly. Nothing was created.'));
            } else {
                items.add(new Item(name, data, '"' + name + '" is not a supported file type. Please send resumes and '
                    + 'job descriptions as ' + String.join(new List<String>(cfg.allowedExtensions), ' or ').toUpperCase()
                    + '. Nothing was created.'));
            }
        }

        void addText(String rawName, String mime, String content, Integer forwardDepth) {
            String name = String.isBlank(rawName) ? 'text attachment' : rawName.trim();
            if (isEmailMime(mime) || name.toLowerCase().endsWith('.eml')) {
                if (String.isBlank(content)) {
                    out.ignored.add(name + ' (empty)');
                } else {
                    addForwardedEmail(name, Blob.valueOf(content), forwardDepth);
                }
                return;
            }
            // 22-12-2026 Anantha (DEF-03): a text file the sender attached (.txt, .csv, .rtf) is rejected with a message
            if (String.isNotBlank(content) && (isSenderTextFile(name) || DOCUMENT_EXTENSIONS.contains(emailFileType(name, mime)))) {
                addFile(name, mime, Blob.valueOf(content), false, true, forwardDepth);
                return;
            }
            out.ignored.add(name);
        }

        /** A forwarded email attached to this email: its files and its text are used as if they were in this email. */
        void addForwardedEmail(String name, Blob data, Integer forwardDepth) {
            if (forwardDepth >= MAX_FORWARD_DEPTH) {
                out.ignored.add(name + ' (forwarded too many times)');
                return;
            }
            Integer maxForwardBytes = forwardedEmailMaxBytes != null ? forwardedEmailMaxBytes : cfg.forwardedEmailMaxMb * 1024 * 1024;
            if (data.size() > maxForwardBytes) {
                items.add(new Item(name, null, 'The forwarded email "' + name + '" is too large to open here. '
                    + 'Please attach the resume or job description files directly. Nothing was created.'));
                return;
            }
            MimePart root;
            try {
                root = parseMime(data.toString(), 0);
            } catch (Exception e) {
                UtilityClass.createElog(e, 'parseEmail', 'parseForwardedEmail');
                items.add(new Item(name, data, 'The forwarded email "' + name + '" could not be read. '
                    + 'Please attach the resume or job description files directly. Nothing was created.'));
                return;
            }
            List<String> plain = new List<String>();
            List<String> html = new List<String>();
            walk(root, forwardDepth + 1, plain, html);
            forwardedTexts.addAll(plain.isEmpty() ? html : plain);
        }

        private void walk(MimePart p, Integer forwardDepth, List<String> plain, List<String> html) {
            if (p.contentType.startsWith('multipart/')) {
                for (MimePart child : p.children) walk(child, forwardDepth, plain, html);
                return;
            }
            String fileName = p.fileName();
            Boolean isAttachment = fileName != null || p.disposition.startsWith('attachment');
            if (p.contentType == 'message/rfc822') {
                // a forwarded email inside the forwarded email
                addForwardedEmail(fileName == null ? 'forwarded email.eml' : fileName, Blob.valueOf(p.body), forwardDepth);
                return;
            }
            if (!isAttachment && p.contentType == 'text/plain') {
                plain.add(p.decodedText());
                return;
            }
            if (!isAttachment && p.contentType == 'text/html') {
                html.add(htmlToText(p.decodedText()));
                return;
            }
            if (!isAttachment) return;
            Boolean attached = p.disposition.startsWith('attachment');
            Boolean inline = p.contentType.startsWith('image/') && !attached
                && (p.disposition.startsWith('inline') || p.header('content-id') != null);
            addFile(fileName == null ? 'attachment' : fileName, p.contentType, p.decodedBlob(), inline, attached, forwardDepth);
        }
    }

    private static Boolean isEmailMime(String mime) {
        return mime != null && mime.toLowerCase().startsWith('message/rfc822');
    }

    // =====================================================================
    // Minimal MIME reader for forwarded emails (.eml)
    // =====================================================================

    @TestVisible
    private class MimePart {
        public Map<String, String> headers = new Map<String, String>();
        public String contentType = 'text/plain';
        public String disposition = '';
        public String body = '';
        public List<MimePart> children = new List<MimePart>();

        public String header(String name) {
            return headers.get(name);
        }

        /** File name from Content-Disposition (filename / filename*) or Content-Type (name). Null when none. */
        public String fileName() {
            String n = headerParam(header('content-disposition'), 'filename');
            if (String.isBlank(n)) n = headerParam(header('content-type'), 'name');
            return String.isBlank(n) ? null : decodeWords(n).trim();
        }

        public Blob decodedBlob() {
            String cte = header('content-transfer-encoding') == null ? '' : header('content-transfer-encoding').toLowerCase().trim();
            if (cte == 'base64') return EncodingUtil.base64Decode(body.replaceAll('[^A-Za-z0-9+/=]', ''));
            if (cte == 'quoted-printable') return Blob.valueOf(decodeQuotedPrintable(body, 'UTF-8'));
            return Blob.valueOf(body);
        }

        public String decodedText() {
            String cte = header('content-transfer-encoding') == null ? '' : header('content-transfer-encoding').toLowerCase().trim();
            String charset = headerParam(header('content-type'), 'charset');
            try {
                if (cte == 'base64') return EncodingUtil.base64Decode(body.replaceAll('[^A-Za-z0-9+/=]', '')).toString();
                if (cte == 'quoted-printable') return decodeQuotedPrintable(body, String.isBlank(charset) ? 'UTF-8' : charset);
            } catch (Exception e) {
                return body;
            }
            return body;
        }
    }

    @TestVisible
    private static MimePart parseMime(String raw, Integer depth) {
        if (depth > MAX_MIME_DEPTH) throw new IntakeException('The forwarded email is nested too deeply.');
        String text = raw == null ? '' : raw.replace('\r\n', '\n');
        Integer sep = text.indexOf('\n\n');
        String headerBlock = sep < 0 ? text : text.substring(0, sep);
        MimePart p = new MimePart();
        p.body = sep < 0 ? '' : text.substring(sep + 2);
        text = null;

        for (String line : headerBlock.replaceAll('\n[ \t]+', ' ').split('\n')) {
            Integer colon = line.indexOf(':');
            if (colon <= 0) continue;
            p.headers.put(line.substring(0, colon).trim().toLowerCase(), line.substring(colon + 1).trim());
        }
        String ct = p.header('content-type');
        if (String.isNotBlank(ct)) p.contentType = ct.substringBefore(';').trim().toLowerCase();
        String cd = p.header('content-disposition');
        if (String.isNotBlank(cd)) p.disposition = cd.trim().toLowerCase();

        if (p.contentType.startsWith('multipart/')) {
            String boundary = headerParam(ct, 'boundary');
            if (String.isBlank(boundary)) return p;
            String delim = '--' + boundary;
            String b = p.body;
            p.body = '';
            Integer pos = b.indexOf(delim);
            while (pos >= 0) {
                Integer start = pos + delim.length();
                if (b.substring(start, Math.min(start + 2, b.length())) == '--') break; // closing delimiter
                Integer next = b.indexOf('\n' + delim, start);
                String segment = next < 0 ? b.substring(start) : b.substring(start, next);
                Integer lineEnd = segment.indexOf('\n');
                segment = lineEnd < 0 ? '' : segment.substring(lineEnd + 1);
                p.children.add(parseMime(segment, depth + 1));
                if (next < 0) break;
                pos = next + 1;
            }
        }
        // message/rfc822 parts keep the raw inner message in body; the collector opens it as a forwarded email
        return p;
    }

    /** Value of one parameter of a MIME header, e.g. filename="CV.pdf", filename*=UTF-8''CV%20A.pdf, boundary=xyz. */
    @TestVisible
    private static String headerParam(String headerValue, String param) {
        if (String.isBlank(headerValue)) return null;
        // RFC 2231 form: param*=charset''percent-encoded
        Matcher ext = Pattern.compile('(?i)(?:^|;)\\s*' + param + '\\*=\\s*"?([^;"]*)"?').matcher(headerValue);
        if (ext.find()) {
            String v = ext.group(1);
            Integer q = v.indexOf('\'\'');
            String charset = q > 0 ? v.substring(0, q) : 'UTF-8';
            String encoded = q >= 0 ? v.substring(q + 2) : v;
            try {
                return EncodingUtil.urlDecode(encoded.replace('+', '%2B'), String.isBlank(charset) ? 'UTF-8' : charset);
            } catch (Exception e) {
                return encoded;
            }
        }
        Matcher quoted = Pattern.compile('(?i)(?:^|;)\\s*' + param + '\\s*=\\s*"([^"]*)"').matcher(headerValue);
        if (quoted.find()) return quoted.group(1);
        Matcher plain = Pattern.compile('(?i)(?:^|;)\\s*' + param + '\\s*=\\s*([^;\\s]+)').matcher(headerValue);
        if (plain.find()) return plain.group(1);
        return null;
    }

    /** Decodes RFC 2047 encoded words in a header value, e.g. =?UTF-8?B?UmVzdW1lLnBkZg==?= */
    @TestVisible
    private static String decodeWords(String value) {
        if (value == null || !value.contains('=?')) return value;
        Matcher m = Pattern.compile('=\\?([^?]+)\\?([BbQq])\\?([^?]*)\\?=').matcher(value);
        String result = '';
        Integer last = 0;
        while (m.find()) {
            result += value.substring(last, m.start()).replaceAll('^\\s+$', '');
            String decoded;
            try {
                decoded = m.group(2).equalsIgnoreCase('B')
                    ? EncodingUtil.base64Decode(m.group(3)).toString()
                    : decodeQuotedPrintable(m.group(3).replace('_', ' '), m.group(1));
            } catch (Exception e) {
                decoded = m.group(0);
            }
            result += decoded;
            last = m.end();
        }
        return result + value.substring(last);
    }

    @TestVisible
    private static String decodeQuotedPrintable(String s, String charset) {
        if (String.isBlank(s)) return s;
        String v = s.replace('=\r\n', '').replace('=\n', '');
        try {
            String pct = v.replace('%', '%25').replace('+', '%2B').replaceAll('=([0-9A-Fa-f]{2})', '%$1');
            return EncodingUtil.urlDecode(pct, String.isBlank(charset) ? 'UTF-8' : charset);
        } catch (Exception e) {
            return v;
        }
    }

    // ---------------- helpers ----------------

    @TestVisible
    private static String bodyOf(Messaging.InboundEmail email) {
        if (String.isNotBlank(email.plainTextBody)) return email.plainTextBody;
        if (String.isNotBlank(email.htmlBody)) return htmlToText(email.htmlBody);
        return null;
    }

    /** Plain text from HTML. Never throws: very large HTML falls back to a simpler conversion. */
    @TestVisible
    private static String htmlToText(String htmlBody) {
        if (String.isBlank(htmlBody)) return htmlBody;
        String h;
        try {
            h = htmlBody
                .replaceAll('(?is)<(script|style)[^>]*>.*?</\\1>', ' ')
                .replaceAll('(?i)<br\\s*/?>', '\n')
                .replaceAll('(?i)</(p|div|li|tr|h[1-6])>', '\n')
                .replaceAll('<[^>]+>', ' ');
        } catch (Exception e) {
            try {
                h = htmlBody.replaceAll('<[^>]{0,2000}>', ' ');
            } catch (Exception e2) {
                return htmlBody.stripHtmlTags();
            }
        }
        try {
            h = h.unescapeHtml4().replaceAll('[ \\t\\x0B\\f\\r]+', ' ').replaceAll('\\n\\s*\\n+', '\n\n');
        } catch (Exception e) {
            h = h.unescapeHtml4();
        }
        return h.trim();
    }

    /**
     * Key that identifies one email. Uses the Message-Id; when an email has none, a key built from the
     * sender, subject, Date header and content (the same email delivered twice gets the same key).
     */
    private static String emailKeyOf(Messaging.InboundEmail email, String fromAddress, String subject, String body) {
        if (String.isNotBlank(email.messageId)) return sha256(email.messageId.trim());
        String dateHeader = '';
        if (email.headers != null) {
            for (Messaging.InboundEmail.Header h : email.headers) {
                if (h.name != null && h.name.equalsIgnoreCase('Date')) dateHeader = h.value;
            }
        }
        List<String> files = new List<String>();
        if (email.binaryAttachments != null) {
            for (Messaging.InboundEmail.BinaryAttachment a : email.binaryAttachments) {
                files.add(a.fileName + ':' + (a.body == null ? 0 : a.body.size()));
            }
        }
        return sha256(fromAddress + '|' + subject + '|' + dateHeader + '|' + (body == null ? '' : body.left(5000))
            + '|' + String.join(files, ','));
    }

    public static String sha256(String s) {
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(s == null ? '' : s)));
    }

    /** Shared with WhatsAppWebhook: behaviour unchanged. Email uses emailFileType(). */
    public static String extensionOf(String fileName, String mimeType) {
        if (String.isNotBlank(fileName) && fileName.contains('.')) {
            String e = fileName.substringAfterLast('.').toLowerCase().trim();
            if (e.length() > 0 && e.length() <= 5) return e;
        }
        return extensionFromMime(mimeType);
    }

    /**
     * Email only: file type from the file name, or from the MIME type when the name has no real extension.
     * "CV - J.Smith" sent as application/pdf is 'pdf' (not 'smith').
     */
    @TestVisible
    private static String emailFileType(String fileName, String mimeType) {
        String fromName = '';
        if (String.isNotBlank(fileName) && fileName.contains('.')) {
            String e = fileName.substringAfterLast('.').toLowerCase().trim();
            if (e.length() > 0 && e.length() <= 5) fromName = e;
        }
        String fromMime = extensionFromMime(mimeType);
        if (fromName != '' && (fromMime == '' || isKnownExtension(fromName))) return fromName;
        if (fromMime != '') return fromMime;
        return fromName;
    }

    private static String extensionFromMime(String mimeType) {
        String m = mimeType == null ? '' : mimeType.toLowerCase();
        if (m.contains('pdf')) return 'pdf';
        if (m.contains('wordprocessingml')) return 'docx';
        if (m.contains('msword')) return 'doc';
        if (m.startsWith('image/')) return m.substringAfter('image/').substringBefore(';');
        return '';
    }

    private static Boolean isKnownExtension(String ext) {
        return DOCUMENT_EXTENSIONS.contains(ext) || IMAGE_EXTENSIONS.contains(ext) || NOISE_EXTENSIONS.contains(ext);
    }

    /** Checksum of a text document (email text): ignores spacing and letter case, so a re-sent text matches. */
    public static String textChecksum(String text) {
        String normalized = text == null ? '' : text.normalizeSpace().toLowerCase();
        return EncodingUtil.convertToHex(Crypto.generateDigest('MD5', Blob.valueOf(normalized)));
    }

    /** Short reference given to the sender when the email could not be saved; the same reference is in Error_Log__c. */
    @TestVisible
    private static String errorReference() {
        return 'EM-' + Datetime.now().formatGmt('yyMMdd-HHmmss') + '-'
            + EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(4).toUpperCase();
    }

    private static Boolean isInlineImage(Messaging.InboundEmail.BinaryAttachment att) {
        String m = att.mimeTypeSubType == null ? '' : att.mimeTypeSubType.toLowerCase();
        if (!m.startsWith('image/')) return false;
        if (att.headers == null) return false;
        // 22-12-2026 Anantha (DEF-03): Content-Disposition decides first; some mail programs (Gmail) also put a
        // Content-ID on real attachments
        String disposition = dispositionOf(att);
        if (disposition.startsWith('attachment')) return false;
        if (disposition.startsWith('inline')) return true;
        for (Messaging.InboundEmail.Header h : att.headers) {
            if (h.name != null && h.name.toLowerCase() == 'content-id') return true;
        }
        return false;
    }

    /** Content-Disposition of an attachment in lower case; '' when the mail program sent none. */
    private static String dispositionOf(Messaging.InboundEmail.BinaryAttachment att) {
        if (att.headers == null) return '';
        for (Messaging.InboundEmail.Header h : att.headers) {
            if (h.name != null && h.name.toLowerCase() == 'content-disposition' && h.value != null) {
                return h.value.trim().toLowerCase();
            }
        }
        return '';
    }

    /** Names that mail programs give to signature logos: image001.png, image.png, Outlook-abc123.png. */
    @TestVisible
    private static Boolean isAutoImageName(String name) {
        return name != null && Pattern.matches('(?i)(image\\d*|outlook-[^.]*)\\.[a-z]{2,5}', name.trim());
    }

    /** A .txt file the sender attached, not one the mail program added (ATT00001.txt, Untitled attachment 00012.txt). */
    @TestVisible
    private static Boolean isSenderTextFile(String name) {
        if (name == null || !name.trim().toLowerCase().endsWith('.txt')) return false;
        return !Pattern.matches('(?i)(att\\d+|untitled attachment \\d+)\\.+txt', name.trim());
    }

    /** Shared with WhatsAppWebhook: behaviour unchanged. */
    public static Blob bodyAsPdf(String subject, String text) {
        String html = '<html><body style="font-family:Arial,Helvetica,sans-serif;font-size:11pt;">'
            + (String.isBlank(subject) ? '' : '<h3>' + subject.escapeHtml4() + '</h3>')
            + '<div style="white-space:pre-wrap;">' + text.escapeHtml4().replace('\n', '<br/>') + '</div></body></html>';
        if (Test.isRunningTest() && !pdfInTests) return null;
        try {
            return Blob.toPdf(html);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'parseEmail', 'bodyAsPdf');
            return null;
        }
    }

    @TestVisible private static Boolean pdfInTests = false;

    private static String safeFileName(String s) {
        String v = s.replaceAll('[\\\\/:*?"<>|\\r\\n\\t]+', ' ').trim();
        return v == '' ? 'Email body' : v;
    }

    private static String validEmailOrNull(String address) {
        if (String.isBlank(address)) return null;
        String a = address.trim();
        if (a.length() > MAX_EMAIL_FIELD) return null;
        return Pattern.matches('^[A-Za-z0-9._%+\\-\']+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}$', a) ? a : null;
    }

    @TestVisible private static Integer ackSentCount = 0;
    @TestVisible private static Integer alertSentCount = 0;

    // =====================================================================
    // Acknowledgement email (OFF by default) and failure alert (OFF until an address is set)
    // One summary per email to the sender, when every file of that email is final.
    // Only for senders in Intake_Setting__mdt.Default.Acknowledgement_Domains__c.
    // Called from ServiceIntakeTrigger, from receive() and from the hourly IntakeRouter job. Never throws.
    // =====================================================================

    /**
     * True when the record will not change any more. A Failed email record that the hourly job will
     * still retry is not final yet, so the sender is not told "not created" before the retry.
     */
    @TestVisible
    private static Boolean isFinal(Service__c s, IntakeRouter.Settings cfg) {
        if (!FINAL_STATUSES.contains(s.Status__c)) return false;
        if (s.Status__c != 'Failed') return true;
        // P10: waiting for the AI service (AI Fallback Email on) is not final until the waiting time is over
        if (cfg.aiFallbackEmail && s.AI_Waiting_Since__c != null) {
            return s.AI_Waiting_Since__c < Datetime.now().addHours(-IntakeRouter.AI_WAIT_HOURS);
        }
        Boolean retried = cfg.retryChannels.contains(s.Source_Channel__c);
        Decimal tries = s.Retry_Count__c == null ? 0 : s.Retry_Count__c;
        Boolean tooOld = s.CreatedDate != null && s.CreatedDate < Datetime.now().addDays(-cfg.retryLookbackDays);
        return !retried || tries >= cfg.maxRetries || tooOld;
    }

    /** Trigger entry: email records that just reached a final status. */
    public static void onServiceAfterUpdate(List<Service__c> newList, Map<Id, Service__c> oldMap) {
        try {
            IntakeRouter.Settings cfg = IntakeRouter.getSettings();
            Set<String> keys = new Set<String>();
            List<Service__c> failed = new List<Service__c>();
            for (Service__c s : newList) {
                if (s.Source_Channel__c != CHANNEL) continue;
                Service__c old = oldMap == null ? null : oldMap.get(s.Id);
                Boolean changed = old == null || old.Status__c != s.Status__c;
                if (!changed || !isFinal(s, cfg)) continue;
                if (cfg.sendAcknowledgement && s.Acknowledged__c != true && String.isNotBlank(s.Email_Message_Key__c)) {
                    keys.add(s.Email_Message_Key__c);
                }
                if (s.Status__c == 'Failed') failed.add(s);
            }
            if (!keys.isEmpty()) notifyGroups(keys);
            if (!failed.isEmpty()) sendFailureAlert(failed, cfg);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'parseEmail', 'onAfterUpdate');
        }
        try {
            deleteTextCopies(newList, oldMap);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'parseEmail', 'deleteTextCopies');
        }
        try {
            postToCandidateChatter(newList, oldMap);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'parseEmail', 'postToCandidateChatter');
        }
    }

    public static final String CHATTER_TAG = '[From email]';

    /**
     * Chatter step 3 (17-12-2026): when an email resume has just finished and created or changed a candidate,
     * one short post goes on that candidate's Chatter feed: what happened, who sent it and which file.
     * No @mention, so nobody is notified except people following the candidate. "No changes" updates are skipped.
     * Errors are logged and never affect the intake.
     */
    @TestVisible
    private static void postToCandidateChatter(List<Service__c> newList, Map<Id, Service__c> oldMap) {
        List<Service__c> done = new List<Service__c>();
        Set<String> senders = new Set<String>();
        for (Service__c s : newList) {
            if (s.Source_Channel__c != CHANNEL || s.Status__c != 'Completed' || s.Account__c == null) continue;
            Service__c old = oldMap == null ? null : oldMap.get(s.Id);
            if (old != null && old.Status__c == s.Status__c) continue;
            if (s.Detected_Type__c != null && s.Detected_Type__c != 'Resume') continue;
            String msg = s.Status_Message__c == null ? '' : s.Status_Message__c.trim();
            if (msg.startsWithIgnoreCase('Updated existing candidate') && msg.containsIgnoreCase('no changes')) continue;
            done.add(s);
            if (String.isNotBlank(s.EmailFrom__c)) senders.add(s.EmailFrom__c.toLowerCase());
        }
        if (done.isEmpty()) return;
        Map<String, String> names = new Map<String, String>();
        if (!senders.isEmpty()) {
            for (User u : [SELECT Name, Email FROM User WHERE Email IN :senders AND IsActive = true ORDER BY CreatedDate LIMIT 200]) {
                if (u.Email != null && !names.containsKey(u.Email.toLowerCase())) names.put(u.Email.toLowerCase(), u.Name);
            }
        }
        List<FeedItem> posts = new List<FeedItem>();
        for (Service__c s : done) {
            posts.add(new FeedItem(ParentId = s.Account__c, Type = 'TextPost', Body = chatterText(s, names).left(10000)));
        }
        for (Database.SaveResult r : Database.insert(posts, false)) {
            if (!r.isSuccess()) {
                UtilityClass.createElog(new IntakeException('Chatter post not saved: ' + r.getErrors()[0].getMessage()),
                    'parseEmail', 'postToCandidateChatter');
            }
        }
    }

    @TestVisible
    private static String chatterText(Service__c s, Map<String, String> names) {
        String msg = String.isBlank(s.Status_Message__c) ? 'Resume processed.' : s.Status_Message__c.trim();
        String sender = String.isBlank(s.EmailFrom__c) ? 'unknown sender'
            : (names.containsKey(s.EmailFrom__c.toLowerCase()) ? names.get(s.EmailFrom__c.toLowerCase()) : s.EmailFrom__c);
        return CHATTER_TAG + ' ' + msg + '\nSent by: ' + sender + (String.isBlank(s.Name) ? '' : ' | File: ' + s.Name);
    }

    /**
     * Email records that finished well (Completed / Duplicate): the PDF text copy of a Word file was only for the AI,
     * so it is deleted (the original file stays on the intake and on the candidate). Kept when the file failed,
     * so the team can see what the AI was given.
     */
    private static void deleteTextCopies(List<Service__c> newList, Map<Id, Service__c> oldMap) {
        Set<Id> done = new Set<Id>();
        for (Service__c s : newList) {
            if (s.Source_Channel__c != CHANNEL) continue;
            Service__c old = oldMap == null ? null : oldMap.get(s.Id);
            if (old != null && old.Status__c == s.Status__c) continue;
            if (s.Status__c == 'Completed' || s.Status__c == 'Duplicate') done.add(s.Id);
        }
        if (done.isEmpty()) return;
        String copyPattern = '%' + IntakeProcessor.TEXT_COPY_SUFFIX;
        Set<Id> copies = new Set<Id>();
        for (ContentDocumentLink l : [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId IN :done AND ContentDocument.Title LIKE :copyPattern
        ]) {
            copies.add(l.ContentDocumentId);
        }
        if (copies.isEmpty()) return;
        List<ContentDocument> docs = new List<ContentDocument>();
        for (Id d : copies) docs.add(new ContentDocument(Id = d));
        for (Database.DeleteResult r : Database.delete(docs, false)) {
            if (!r.isSuccess()) {
                UtilityClass.createElog(new IntakeException('Text copy not deleted: ' + r.getErrors()[0].getMessage()),
                    'parseEmail', 'deleteTextCopies');
            }
        }
    }

    /** Catch-up from the hourly job: finished emails whose acknowledgement was not sent yet. */
    public static void sendPendingAcknowledgements(Datetime since) {
        IntakeRouter.Settings cfg = IntakeRouter.getSettings();
        if (!cfg.sendAcknowledgement) return;
        Set<String> keys = new Set<String>();
        for (Service__c s : [
            SELECT Email_Message_Key__c FROM Service__c
            WHERE Source_Channel__c = :CHANNEL AND Acknowledged__c = false
              AND Email_Message_Key__c != null AND CreatedDate >= :since
              AND Status__c IN :FINAL_STATUSES
            LIMIT 200
        ]) {
            keys.add(s.Email_Message_Key__c);
        }
        if (!keys.isEmpty()) notifyGroups(keys);
    }

    /** Fields the acknowledgement needs (also used by tests to load records the same way). */
    @TestVisible
    private static final String ACK_FIELDS = 'Id, Name, Status__c, Status_Message__c, Detected_Type__c, EmailFrom__c, '
        + 'Email_Subject__c, Email_Message_Key__c, Email_Message_Id__c, Acknowledged__c, CreatedDate, Source_Channel__c, '
        + 'Retry_Count__c, AI_Waiting_Since__c, Account__c, Account__r.Name, Account__r.Phone, Opportunity__c, Opportunity__r.Name, '
        + 'Opportunity__r.Account.Name';

    /** Tests: pretend this many sends failed (the records must then stay unacknowledged for the hourly retry). */
    @TestVisible private static Boolean failSendsInTest = false;

    private static void notifyGroups(Set<String> keys) {
        IntakeRouter.Settings cfg = IntakeRouter.getSettings();
        Map<String, List<Service__c>> byKey = new Map<String, List<Service__c>>();
        for (Service__c s : (List<Service__c>) Database.query(
            'SELECT ' + ACK_FIELDS + ' FROM Service__c WHERE Email_Message_Key__c IN :keys ORDER BY CreatedDate ASC, Name ASC'
        )) {
            if (!byKey.containsKey(s.Email_Message_Key__c)) byKey.put(s.Email_Message_Key__c, new List<Service__c>());
            byKey.get(s.Email_Message_Key__c).add(s);
        }

        // Senders who are Salesforce users get the email by user Id (does not count against the daily email limit)
        Set<String> senders = new Set<String>();
        for (List<Service__c> grp : byKey.values()) {
            if (String.isNotBlank(grp[0].EmailFrom__c)) senders.add(grp[0].EmailFrom__c.trim().toLowerCase());
        }
        Map<String, User> userByEmail = new Map<String, User>();
        if (!senders.isEmpty()) {
            for (User u : [SELECT Id, FirstName, Email FROM User
                           WHERE IsActive = true AND UserType = 'Standard' AND Email IN :senders]) {
                userByEmail.put(u.Email.toLowerCase(), u);
            }
        }

        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        List<List<Service__c>> mailGroups = new List<List<Service__c>>();
        List<Service__c> mark = new List<Service__c>();
        String base = System.Url.getOrgDomainUrl().toExternalForm();
        Id fromAddressId = orgWideAddressId(cfg.acknowledgementFromAddress);
        Branding brand = getBranding();

        for (String key : byKey.keySet()) {
            List<Service__c> grp = byKey.get(key);
            Boolean allFinal = true;
            Boolean alreadySent = false;
            for (Service__c s : grp) {
                if (!isFinal(s, cfg)) allFinal = false;
                if (s.Acknowledged__c == true) alreadySent = true;
            }
            if (!allFinal || alreadySent) continue;

            String to = grp[0].EmailFrom__c;
            if (!cfg.canAcknowledge(to)) {
                // nothing will be sent for this email: close it so the hourly job does not look at it again
                for (Service__c s : grp) mark.add(new Service__c(Id = s.Id, Acknowledged__c = true));
                continue;
            }
            User u = userByEmail.get(to.trim().toLowerCase());
            Ack a = buildAcknowledgement(grp, base, cfg, brand, u == null ? null : u.FirstName);
            if (a.lineCount == 0) {
                for (Service__c s : grp) mark.add(new Service__c(Id = s.Id, Acknowledged__c = true));
                continue;
            }

            Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
            if (u != null) {
                m.setTargetObjectId(u.Id);
            } else {
                m.setToAddresses(new List<String>{ to });
            }
            m.setSubject(a.subject);
            m.setHtmlBody(a.html);
            m.setPlainTextBody(a.text);
            m.setSaveAsActivity(false);
            m.setUseSignature(false);
            m.setCharset('UTF-8');
            String originalId = grp[0].Email_Message_Id__c;
            if (String.isNotBlank(originalId)) {
                // reply in the same conversation as the sender's email
                m.setInReplyTo(originalId);
                m.setReferences(originalId);
            }
            if (fromAddressId != null) m.setOrgWideEmailAddressId(fromAddressId);
            mails.add(m);
            mailGroups.add(grp);
        }

        // Mark as acknowledged only what was really handed over for sending; failures stay open for the hourly retry
        List<Boolean> sent = sendAcknowledgements(mails);
        for (Integer i = 0; i < mails.size(); i++) {
            if (!sent[i]) continue;
            for (Service__c s : mailGroups[i]) mark.add(new Service__c(Id = s.Id, Acknowledged__c = true));
        }
        if (!mark.isEmpty()) Database.update(mark, false);
        if (Test.isRunningTest()) {
            for (Boolean ok : sent) if (ok) ackSentCount++;
        }
    }

    /** Sends the acknowledgements one by one in a single call; returns true per email that was accepted. */
    private static List<Boolean> sendAcknowledgements(List<Messaging.SingleEmailMessage> mails) {
        List<Boolean> ok = new List<Boolean>();
        for (Integer i = 0; i < mails.size(); i++) ok.add(false);
        if (mails.isEmpty()) return ok;
        if (Test.isRunningTest()) {
            for (Integer i = 0; i < mails.size(); i++) ok[i] = !failSendsInTest;
            return ok;
        }
        try {
            List<Messaging.SendEmailResult> results = Messaging.sendEmail(mails, false);
            for (Integer i = 0; i < results.size(); i++) {
                ok[i] = results[i].isSuccess();
                if (!ok[i]) {
                    List<String> errs = new List<String>();
                    for (Messaging.SendEmailError err : results[i].getErrors()) errs.add(err.getMessage());
                    UtilityClass.createElog(new IntakeException('Acknowledgement not sent (will retry hourly): '
                        + String.join(errs, '; ')), 'parseEmail', 'sendAcknowledgement');
                }
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'parseEmail', 'sendAcknowledgement');
        }
        return ok;
    }

    /** P10: failure alert for email records that became final without a status change (gave up waiting for the AI). */
    public static void alertFinalFailures(List<Service__c> failed) {
        List<Service__c> email = new List<Service__c>();
        for (Service__c s : failed) if (s.Source_Channel__c == CHANNEL) email.add(s);
        if (!email.isEmpty()) sendFailureAlert(email, IntakeRouter.getSettings());
    }

    /** One alert to the team when email records finally failed (after all automatic retries). */
    private static void sendFailureAlert(List<Service__c> failed, IntakeRouter.Settings cfg) {
        if (cfg.failureAlertEmails == null || cfg.failureAlertEmails.isEmpty()) return;
        String base = System.Url.getOrgDomainUrl().toExternalForm();
        List<String> lines = new List<String>{
            IntakeText.get('ALERT_INTRO', 'These email intake records could not be processed, even after the automatic retries.'),
            IntakeText.get('ALERT_ACTION', 'Please open each record, check the message, and re-send or process the file manually.'),
            ''
        };
        for (Service__c s : failed) {
            lines.add('- ' + s.Name + ' (from ' + (s.EmailFrom__c == null ? 'unknown sender' : s.EmailFrom__c) + ')');
            if (String.isNotBlank(s.Status_Message__c)) lines.add('    ' + s.Status_Message__c.left(500));
            lines.add('    ' + base + '/' + s.Id);
        }
        lines.add('');
        lines.add(IntakeText.get('ALERT_FOOTER', 'This is an automated message from Salesforce.'));
        Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
        m.setToAddresses(cfg.failureAlertEmails);
        m.setSubject(IntakeText.fill('ALERT_SUBJECT', 'Email intake: {0} file(s) could not be processed', new List<Object>{ failed.size() }));
        m.setPlainTextBody(String.join(lines, '\n'));
        m.setSaveAsActivity(false);
        m.setUseSignature(false);
        Id fromAddressId = orgWideAddressId(cfg.acknowledgementFromAddress);
        if (fromAddressId != null) m.setOrgWideEmailAddressId(fromAddressId);
        sendAll(new List<Messaging.SingleEmailMessage>{ m }, 'sendFailureAlert');
        if (Test.isRunningTest()) alertSentCount++;
    }

    private static void sendAll(List<Messaging.SingleEmailMessage> mails, String method) {
        if (mails.isEmpty() || Test.isRunningTest()) return;
        try {
            Messaging.sendEmail(mails, false);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'parseEmail', method);
        }
    }

    private static Id orgWideAddressId(String address) {
        if (String.isBlank(address)) return null;
        List<OrgWideEmailAddress> found = [SELECT Id FROM OrgWideEmailAddress WHERE Address = :address.trim() LIMIT 1];
        return found.isEmpty() ? null : found[0].Id;
    }

    /** True for the "email text" record of an email with files that turned out not to be a JD (not worth reporting). */
    /** The row for the email text itself (no attachment, or the text read as a JD / resume), not for a file. */
    @TestVisible
    private static Boolean isEmailItself(Service__c s) {
        if (s.Name == null) return false;
        if (s.Name == 'Email with no attachment' || s.Name.startsWith(BODY_WITH_FILES_PREFIX) || s.Name.startsWith('Email - ')) return true;
        String subj = String.isBlank(s.Email_Subject__c) ? null : s.Email_Subject__c.trim().left(80);
        return subj != null && s.Name == subj && s.Status__c == STATUS_REJECTED && s.Detected_Type__c == 'Other';
    }

    private static Boolean isUnusedEmailText(Service__c s) {
        return s.Name != null && s.Name.startsWith(BODY_WITH_FILES_PREFIX)
            && s.Status__c == STATUS_REJECTED && s.Detected_Type__c == 'Other';
    }

    /** Status messages are shared with Qbay Home uploads; reword upload-screen instructions for an email sender. */
    @TestVisible
    private static String forEmailSender(String message) {
        if (message == null) return null;
        return message
            .replaceAll('\\s*Please upload it as an? [A-Za-z ]+, or choose Auto-detect\\.', '')
            .replace('upload again', 'send it again')
            .replace('upload the file again', 'send the file again')
            .replace('Please try again.', 'It will be checked by the team.');
    }

    /**
     * Sample acknowledgement for the Intake Configuration tab, built with the current settings, branding and wording.
     * Uses in-memory sample records only: nothing is saved and nothing is sent. Keys: subject, html, text.
     */
    public static Map<String, String> previewAcknowledgement() {
        Service__c resume = new Service__c(Name = 'Priya_Sharma_Resume.pdf', Status__c = 'Completed', Detected_Type__c = 'Resume',
            Status_Message__c = 'Created candidate Priya Sharma.', Email_Subject__c = 'Profiles for the Salesforce Developer role',
            Email_Message_Key__c = 'PREVIEW01', Source_Channel__c = CHANNEL, Account__c = Id.valueOf('001000000000000AAA'));
        resume.putSObject('Account__r', new Account(Name = 'Priya Sharma', Phone = '+91 98450 12345'));
        Service__c jd = new Service__c(Name = 'Salesforce_Developer_JD.docx', Status__c = 'Completed',
            Detected_Type__c = 'Job Description', Status_Message__c = 'Created opportunity Salesforce Developer.',
            Email_Message_Key__c = 'PREVIEW01', Source_Channel__c = CHANNEL, Opportunity__c = Id.valueOf('006000000000000AAA'));
        Opportunity opp = new Opportunity(Name = 'Salesforce Developer');
        opp.putSObject('Account', new Account(Name = 'Acme Corp'));
        jd.putSObject('Opportunity__r', opp);
        Service__c dup = new Service__c(Name = 'Arun_Kumar_CV.pdf', Status__c = 'Duplicate',
            Status_Message__c = 'This file was already uploaded on 26 Nov 2026 18:14.', Email_Message_Key__c = 'PREVIEW01',
            Source_Channel__c = CHANNEL, Account__c = Id.valueOf('001000000000001AAA'));
        Service__c img = new Service__c(Name = 'scanned_resume.jpg', Status__c = 'Rejected',
            Status_Message__c = '"scanned_resume.jpg" is an image. Images cannot be read. Nothing was created.',
            Email_Message_Key__c = 'PREVIEW01', Source_Channel__c = CHANNEL);
        Ack a = buildAcknowledgement(new List<Service__c>{ resume, jd, dup, img }, System.Url.getOrgDomainUrl().toExternalForm(),
            IntakeRouter.getSettings(), getBranding(), UserInfo.getFirstName());
        return new Map<String, String>{ 'subject' => a.subject, 'html' => a.html, 'text' => a.text };
    }

    /** Plain-text version of the acknowledgement (kept for tests and support checks). */
    @TestVisible
    private static String acknowledgementSummary(List<Service__c> grp, String base) {
        return buildAcknowledgement(grp, base, IntakeRouter.getSettings(), getBranding(), null).text;
    }

    // =====================================================================
    // Acknowledgement content (simple: greeting, one line per file, sign-off)
    // =====================================================================

    /** Words that mark our own acknowledgement; a reply that quotes it is not a new resume or JD. */
    @TestVisible private static final String ACK_REFERENCE_PREFIX = 'Reference: EM-';
    private static final String OLD_ACK_MARKER = 'has been processed in Salesforce.';

    public class Ack {
        public String subject;
        public String html;
        public String text;
        public Integer lineCount = 0;
    }

    /** One file in the acknowledgement: kind ok / info / error. */
    public class AckLine {
        public String kind;
        public String title;
        public String text;
        public String note;
        public String action;
        public String url;
    }

    /** Company branding for the acknowledgement (Intake_Branding__mdt "Default"; blank values fall back safely). */
    public class Branding {
        public String companyName;
        public String logoUrl;
        public String accent = '#EA6630';
        public String signOff;
        public String footerText;
        public String helpText;
    }

    @TestVisible
    private static Branding getBranding() {
        Branding b = new Branding();
        try {
            Intake_Branding__mdt rec = Intake_Branding__mdt.getInstance('Default');
            if (rec != null) {
                b.companyName = trimToNull(rec.Company_Name__c);
                b.logoUrl = trimToNull(rec.Logo_URL__c);
                String colour = trimToNull(rec.Accent_Colour__c);
                if (colour != null && Pattern.matches('#[0-9A-Fa-f]{6}', colour)) b.accent = colour;
                b.signOff = trimToNull(rec.Sign_Off__c);
                b.footerText = trimToNull(rec.Footer_Text__c);
                b.helpText = trimToNull(rec.Help_Text__c);
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'parseEmail', 'getBranding');
        }
        if (b.signOff == null) b.signOff = b.companyName == null ? 'Salesforce' : b.companyName;
        if (b.logoUrl != null && !b.logoUrl.startsWithIgnoreCase('https://')) b.logoUrl = null;
        return b;
    }

    private static String trimToNull(String s) {
        return String.isBlank(s) ? null : s.trim();
    }

    @TestVisible
    private static Ack buildAcknowledgement(List<Service__c> grp, String base, IntakeRouter.Settings cfg,
            Branding brand, String firstName) {
        Ack a = new Ack();
        List<AckLine> lines = new List<AckLine>();
        Integer okCount = 0, infoCount = 0, errorCount = 0;
        for (Service__c s : grp) {
            if (isUnusedEmailText(s)) continue;
            AckLine l = lineFor(s, base, cfg);
            lines.add(l);
            if (l.kind == 'ok') okCount++;
            else if (l.kind == 'info') infoCount++;
            else errorCount++;
        }
        a.lineCount = lines.size();

        String subject = String.isBlank(grp[0].Email_Subject__c) ? '(no subject)' : grp[0].Email_Subject__c.trim();
        String reference = BATCH_PREFIX + (grp[0].Email_Message_Key__c == null ? String.valueOf(grp[0].Id).right(8)
            : grp[0].Email_Message_Key__c.left(8)).toUpperCase();

        // Subject: RE: <original> - 2 added, 1 already in Salesforce, 1 needs action
        List<String> counts = new List<String>();
        // Texts: custom labels, or Intake Message records when "Use Custom Wording" is on (IntakeText)
        if (okCount > 0) counts.add(IntakeText.formatLabel('ACK_COUNT_ADDED', System.Label.Intake_Ack_Count_Added, new List<Object>{ okCount }));
        if (infoCount > 0) counts.add(IntakeText.formatLabel('ACK_COUNT_EXISTING', System.Label.Intake_Ack_Count_Existing, new List<Object>{ infoCount }));
        if (errorCount > 0) counts.add(errorCount == 1
            ? IntakeText.formatLabel('ACK_COUNT_ACTION_ONE', System.Label.Intake_Ack_Count_Action_One, new List<Object>{ errorCount })
            : IntakeText.formatLabel('ACK_COUNT_ACTION_MANY', System.Label.Intake_Ack_Count_Action_Many, new List<Object>{ errorCount }));
        String prefix = subject.toLowerCase().startsWith('re:') ? '' : 'RE: ';
        a.subject = (prefix + subject + (counts.isEmpty() ? '' : ' - ' + String.join(counts, ', '))).left(250);

        String greeting = String.isBlank(firstName) ? IntakeText.get('ACK_GREETING_NO_NAME', System.Label.Intake_Ack_Greeting_NoName)
            : IntakeText.formatLabel('ACK_GREETING', System.Label.Intake_Ack_Greeting, new List<Object>{ firstName.trim() });
        // 22-12-2026 (QA EML-V-006 / DEF-08): count the attached files, not the rows; the email text is not a file
        Integer fileCount = 0;
        for (Service__c s : grp) if (!isUnusedEmailText(s) && !isEmailItself(s)) fileCount++;
        String fileWord = fileCount == 0 ? IntakeText.get('ACK_NO_FILE', 'no attachment')
            : fileCount == 1 ? IntakeText.get('ACK_ONE_FILE', System.Label.Intake_Ack_One_File)
            : IntakeText.formatLabel('ACK_FILES', System.Label.Intake_Ack_Files, new List<Object>{ fileCount });
        String intro = IntakeText.formatLabel('ACK_INTRO', System.Label.Intake_Ack_Intro, new List<Object>{ subject, fileWord });
        // the reference must stay "Reference: EM-..." so a reply to this email is recognised (isAcknowledgementReply)
        String referenceText = IntakeText.get('ACK_REFERENCE', System.Label.Intake_Ack_Reference);
        if (!referenceText.contains('Reference: {0}')) referenceText = System.Label.Intake_Ack_Reference;
        String footer = referenceText.replace('{0}', reference)
            + (brand.footerText == null ? '' : ' ' + brand.footerText);
        String openText = IntakeText.get('ACK_OPEN', System.Label.Intake_Ack_Open);
        String thanksText = IntakeText.get('ACK_THANKS', System.Label.Intake_Ack_Thanks);

        // ---------- plain text ----------
        List<String> t = new List<String>{ greeting, '', intro, '' };
        for (AckLine l : lines) {
            t.add(icon(l.kind) + ' ' + l.title + ' - ' + l.text + '.');
            if (l.note != null) t.add('   ' + l.note);
            if (l.action != null) t.add('   ' + l.action);
            if (l.url != null) t.add('   ' + openText + ': ' + l.url);
            t.add('');
        }
        if (brand.helpText != null) { t.add(brand.helpText); t.add(''); }
        t.add(thanksText);
        t.add(brand.signOff);
        t.add('');
        t.add(footer);
        a.text = String.join(t, '\n');

        // ---------- HTML (inline styles: works in Outlook and Gmail) ----------
        String h = '<div style="font-family:Segoe UI,Arial,sans-serif;font-size:14px;line-height:1.6;color:#1F1F1F;max-width:640px;">';
        if (brand.logoUrl != null) {
            h += '<img src="' + brand.logoUrl.escapeHtml4() + '" alt="' + esc(brand.companyName == null ? '' : brand.companyName)
                + '" height="30" style="height:30px;display:block;margin-bottom:6px;">';
        } else if (brand.companyName != null) {
            h += '<div style="font-weight:600;font-size:16px;margin-bottom:6px;">' + esc(brand.companyName) + '</div>';
        }
        h += '<div style="border-top:3px solid ' + brand.accent + ';margin:0 0 18px;"></div>';
        h += '<p style="margin:0 0 12px;">' + esc(greeting) + '</p>';
        h += '<p style="margin:0 0 12px;">' + esc(intro).replace('&quot;' + esc(subject) + '&quot;',
            '<b>&quot;' + esc(subject) + '&quot;</b>') + '</p>';
        h += '<table role="presentation" cellpadding="0" cellspacing="0" style="width:100%;border-collapse:collapse;margin:4px 0 16px;">';
        for (AckLine l : lines) {
            h += '<tr><td style="width:30px;padding:10px 0;border-bottom:1px solid #EEE8E4;vertical-align:top;font-size:16px;">'
                + icon(l.kind) + '</td><td style="padding:10px 0;border-bottom:1px solid #EEE8E4;vertical-align:top;">'
                + '<b>' + esc(l.title) + '</b> &mdash; ' + esc(l.text) + '.';
            if (l.url != null) {
                h += ' <a href="' + l.url.escapeHtml4() + '" style="color:#6B2F48;font-weight:600;text-decoration:none;">'
                    + esc(openText) + '</a>';
            }
            if (l.note != null) h += '<br><span style="color:#5F6368;">' + esc(l.note) + '</span>';
            if (l.action != null) h += '<br><span style="color:#B03A2E;font-weight:600;">' + esc(l.action) + '</span>';
            h += '</td></tr>';
        }
        h += '</table>';
        if (brand.helpText != null) h += '<p style="margin:0 0 12px;">' + esc(brand.helpText) + '</p>';
        h += '<p style="margin:0 0 16px;">' + esc(thanksText) + '<br>' + esc(brand.signOff) + '</p>';
        h += '<p style="margin:0;font-size:12px;color:#5F6368;">' + esc(footer) + '</p>';
        h += '</div>';
        a.html = h;
        return a;
    }

    private static String icon(String kind) {
        return kind == 'ok' ? '✅' : (kind == 'info' ? 'ℹ️' : '❌');
    }

    private static String esc(String s) {
        return s == null ? '' : s.escapeHtml4();
    }

    private static String recordUrl(String base, String objectName, Id recordId) {
        return recordId == null ? null : base + '/lightning/r/' + objectName + '/' + recordId + '/view';
    }

    /** Turns the technical status message of one record into a short line for the sender. */
    @TestVisible
    private static AckLine lineFor(Service__c s, String base, IntakeRouter.Settings cfg) {
        AckLine l = new AckLine();
        String m = s.Status_Message__c == null ? '' : s.Status_Message__c;
        String lower = m.toLowerCase();
        l.title = s.Name;

        if (s.Status__c == 'Completed') {
            l.kind = 'ok';
            Boolean isJd = s.Detected_Type__c == 'Job Description' || (s.Opportunity__c != null && s.Detected_Type__c != 'Resume');
            if (isJd) {
                if (s.Opportunity__c != null && s.Opportunity__r != null && s.Opportunity__r.Name != null) l.title = s.Opportunity__r.Name;
                String client = s.Opportunity__r != null && s.Opportunity__r.Account != null ? s.Opportunity__r.Account.Name : null;
                l.text = (lower.startsWith('updated open opportunity')
                        ? IntakeText.get('ACK_JD_UPDATED', 'existing requirement updated')
                        : IntakeText.get('ACK_JD_CREATED', 'new requirement created'))
                    + (String.isBlank(client) ? '' : ' ' + IntakeText.fill('ACK_JD_FOR_CLIENT', 'for {0}', new List<Object>{ client }));
                String marker = 'possible duplicate of the open opportunity "';
                Integer at = lower.indexOf(marker);
                if (at >= 0) {
                    String rest = m.substring(at + marker.length());
                    String other = rest.contains('"') ? rest.substringBefore('"') : null;
                    l.note = other == null
                        ? IntakeText.get('ACK_NOTE_POSSIBLE_DUP', 'This may be the same as the open requirement. Please check.')
                        : IntakeText.fill('ACK_NOTE_POSSIBLE_DUP_NAMED',
                            'This may be the same as the open requirement "{0}". Please check.', new List<Object>{ other });
                }
                l.url = recordUrl(base, 'Opportunity', s.Opportunity__c);
            } else {
                if (s.Account__c != null && s.Account__r != null && s.Account__r.Name != null) l.title = s.Account__r.Name;
                Boolean created = lower.contains('created candidate');
                l.text = created || !lower.contains('updated existing candidate')
                    ? IntakeText.get('ACK_CANDIDATE_CREATED', 'new candidate created')
                    : IntakeText.get('ACK_CANDIDATE_UPDATED', 'existing candidate updated');
                List<String> notes = new List<String>();
                if (lower.contains('please check: a candidate named')) {
                    notes.add(IntakeText.get('ACK_NOTE_SAME_NAME',
                        'A candidate with the same name already exists. Please check if it is the same person.'));
                }
                if (lower.contains('is also on the existing candidate')) {
                    notes.add(IntakeText.get('ACK_NOTE_SAME_PHONE', 'This phone number is also on another candidate. Please check.'));
                }
                if (created && s.Account__r != null && looksLikePlaceholderPhone(s.Account__r.Phone)) {
                    notes.add(IntakeText.get('ACK_NOTE_CHECK_PHONE', System.Label.Intake_Ack_Check_Phone));
                }
                if (!notes.isEmpty()) l.note = String.join(notes, ' ');
                l.url = recordUrl(base, 'Account', s.Account__c);
            }
            return l;
        }

        if (s.Status__c == 'Duplicate') {
            l.kind = 'info';
            String marker = 'already uploaded on ';
            Integer at = lower.indexOf(marker);
            if (at >= 0) {
                String sentOn = m.substring(at + marker.length()).substringBefore('.').trim();
                // "26 Nov 2026 18:14" -> "26 Nov 2026"
                List<String> parts = sentOn.split(' ');
                if (parts.size() >= 3) sentOn = parts[0] + ' ' + parts[1] + ' ' + parts[2];
                l.text = IntakeText.fill('ACK_DUP_SENT_ON', 'already in Salesforce (sent on {0}). Nothing new was created',
                    new List<Object>{ sentOn });
            } else if (lower.contains('a candidate named') || lower.contains('candidates named')) {
                l.text = IntakeText.get('ACK_DUP_SAME_NAME', 'a candidate with this name is already in Salesforce. Nothing new was created');
            } else {
                l.text = IntakeText.get('ACK_DUP_GENERIC', 'already in Salesforce. Nothing new was created');
            }
            l.url = s.Account__c != null ? recordUrl(base, 'Account', s.Account__c) : recordUrl(base, 'Opportunity', s.Opportunity__c);
            return l;
        }

        // Rejected / Failed
        l.kind = 'error';
        if (s.Status__c == 'Failed') {
            l.text = IntakeText.get('ACK_FAILED', 'could not be processed');
            l.action = cfg.failureAlertEmails != null && !cfg.failureAlertEmails.isEmpty()
                ? IntakeText.get('ACK_FAILED_TEAM_TOLD', 'Our team has been told and will look into it.')
                : IntakeText.get('ACK_FAILED_SEND_LATER', 'Please send it again later.');
            return l;
        }
        if (lower.contains('already exists as')) {
            l.kind = 'info';
            l.text = IntakeText.get('ACK_OTHER_RECORD_TYPE',
                'this person is already in Salesforce as another type of record (for example an employee). Nothing was changed');
            return l;
        }
        for (List<String> rule : REJECT_RULES) {
            Boolean hit = false;
            for (String key : rule[0].split('\\|')) {
                if (lower.contains(key)) { hit = true; break; }
            }
            if (hit) {
                l.text = IntakeText.get('REJECT_' + rule[3], rule[1]);
                l.action = IntakeText.get('REJECT_' + rule[3] + '_ACTION', rule[2]);
                return l;
            }
        }
        // anything else: the original message, worded for an email sender
        l.text = forEmailSender(m).removeEnd('.').trim();
        if (String.isBlank(l.text)) l.text = IntakeText.get('ACK_FAILED', 'could not be processed');
        return l;
    }

    /**
     * contains (any of, |-separated, lower case) -> short reason, what to do, wording key. First match wins.
     * The wording key links to Intake_Message__mdt REJECT_<key> and REJECT_<key>_ACTION (custom wording).
     */
    private static final List<List<String>> REJECT_RULES = new List<List<String>>{
        // first: the locked-PDF message also contains words that later rules look for (IntakeFileCheck, 30-11-2026).
        // Also IntakeRouter.PASSWORD_PDF_MESSAGE (WhatsApp, and email intakes of 30-11 to 02-12-2026). Not the bare word
        // "password-protected": the "not a resume" message mentions it as a hint (02-12-2026).
        new List<String>{ IntakeFileCheck.LOCKED_MARKER + '|is password-protected and cannot be read', 'could not be read (it is password-protected)',
            'Please send it again without a password, for example as a new PDF or as a Word file.', 'PASSWORD' },
        // P10: the AI provider could not process the file (IntakeRouter, AI Fallback Email on)
        new List<String>{ 'could not be read by the ai service', 'could not be read',
            'Please check it is a readable PDF or DOCX file.', 'AI_UNREADABLE' },
        new List<String>{ 'is an image', 'could not be read (it is an image)',
            'Please send it as a PDF or DOCX file.', 'IMAGE' },
        new List<String>{ 'is larger than', 'is too large to process',
            'Please send a smaller file (for example a PDF without scanned pages).', 'TOO_LARGE' },
        new List<String>{ 'can carry at most', 'was not processed (too many files in one email)',
            'Please send it in another email.', 'TOO_MANY_FILES' },
        new List<String>{ 'old word format', 'could not be read (old Word format)',
            'Please save it as PDF or DOCX and send it again.', 'OLD_WORD' },
        new List<String>{ 'outlook item (.msg)', 'could not be read (Outlook item)',
            'Please attach the resume or job description file directly.', 'OUTLOOK_MSG' },
        new List<String>{ 'not a supported file type', 'is not a supported file type',
            'Please send it as a PDF or DOCX file.', 'UNSUPPORTED' },
        new List<String>{ 'the forwarded email', 'could not be opened (forwarded email)',
            'Please attach the resume or job description files directly.', 'FORWARDED' },
        new List<String>{ 'no resume or job description was found', 'no resume or job description was found',
            'Please attach the resume or job description as a PDF or DOCX file.', 'NOTHING_FOUND' },
        new List<String>{ 'no email, phone number or linkedin', 'no email or phone number was found in the file',
            'Please add the contact details as text in the file and send it again.', 'NO_CONTACT' },
        new List<String>{ 'could not find the candidate', 'no candidate name or contact details were found',
            'Please add the contact details as text in the file and send it again.', 'NO_CANDIDATE' },
        new List<String>{ 'no company name', 'no client name was found',
            'Please add the client name to the job description and send it again.', 'NO_CLIENT' },
        new List<String>{ 'ai response could not be read', 'could not be read',
            'Please check it is a readable PDF or DOCX file.', 'AI_UNREADABLE' },
        new List<String>{ 'unreadable or empty', 'could not be read',
            'Please check the file opens normally, or send it as a PDF.', 'EMPTY_FILE' },
        new List<String>{ 'not a resume or a job description|does not look like|looks like a resume, not|'
            + 'looks like a job description, not|no job description could be read',
            'does not look like a resume or a job description',
            'If it is one, please send it as a text-based PDF or DOCX file.', 'NOT_RESUME_JD' }
    };

    /** True for numbers that look made up or cut off: too short, one digit repeated, long runs of zeros, 1234567890. */
    @TestVisible
    private static Boolean looksLikePlaceholderPhone(String phone) {
        if (String.isBlank(phone)) return false;
        String d = phone.replaceAll('[^0-9]', '');
        if (d.length() == 12 && d.startsWith('91')) d = d.substring(2);
        else if (d.length() == 11 && d.startsWith('0')) d = d.substring(1);
        if (d.length() < 10) return true;
        if (Pattern.matches('(\\d)\\1+', d)) return true;
        if (d.contains('00000')) return true;
        return d == '1234567890' || d == '0123456789' || d == '9876543210';
    }

    /** A reply to (or forward of) one of our acknowledgements: its text is not a new resume or JD. */
    @TestVisible
    private static Boolean isAcknowledgementReply(String body) {
        if (String.isBlank(body)) return false;
        return body.contains(ACK_REFERENCE_PREFIX) || body.contains(OLD_ACK_MARKER);
    }
}