/**
 * Shared intake step for channels where the document type is not known up front
 * (email today, WhatsApp later). One class, four parts:
 *
 * 1. Router (Queueable)   - for ONE Service__c (one file): identifies the file as Resume / Job Description /
 *                           Other from its content, then hands resumes and JDs to IntakeProcessor
 *                           (the same engine the Qbay Home uploaders use).
 * 2. Classifier           - classify(): calls the Intake_Document_Classifier prompt template with the file.
 * 3. Retry job (inner class RetryJob, Schedulable, hourly) - retries Failed records and restarts stuck ones, only for the
 *                           channels listed in Intake_Setting__mdt.Default.Retry_Channels__c (default Email).
 * 4. Settings             - getSettings(): reads Intake_Setting__mdt (record "Default") with safe defaults.
 *
 * Status flow: New -> Queued (IntakeProcessor -> Completed / Duplicate / Rejected / Failed)
 *              New -> Rejected (not a resume or JD)
 *              New -> Failed   (AI error; retried by the hourly job)
 *
 * Email only: the files of one email run as one chain (startEmailChain): each file is identified in turn,
 * then IntakeProcessor creates the records one file after another (Upload_Batch__c), so two files of the
 * same email can never create the same candidate twice. WhatsApp keeps using start() unchanged.
 */
public without sharing class IntakeRouter implements Queueable, Database.AllowsCallouts {

    public static final String STATUS_NEW = 'New';
    public static final Set<String> FINAL_STATUSES = new Set<String>{ 'Completed', 'Duplicate', 'Rejected', 'Failed' };
    public static final String TEMPLATE = 'Intake_Document_Classifier';
    public static final String JOB_NAME = 'Intake Retry (hourly)';
    public static final String EMAIL_CHANNEL = 'Email';
    public static final String PASSWORD_PDF_MESSAGE =
        'This PDF is password-protected and cannot be read, so no record was created. Please remove the password and send it again.';

    @TestVisible private static String mockResponse;
    /** Tests only: overrides Intake Setting "Stuck Minutes" when set (null = use the setting, default 60). */
    @TestVisible private static Integer stuckMinutes;
    /** Built-in default of Intake Setting "Retry Lookback Days" (kept for existing callers). */
    public static final Integer LOOKBACK_DAYS = 3;

    private Id serviceId;
    private Boolean emailChain = false;

    /** Used to route one intake record. */
    public IntakeRouter(Id serviceId) {
        this.serviceId = serviceId;
    }

    /** Email: route one record, then continue with the next file of the same email (see startEmailChain). */
    public IntakeRouter(Id serviceId, Boolean emailChain) {
        this.serviceId = serviceId;
        this.emailChain = emailChain == true;
    }

    @TestVisible private static Id lastChainedRouterId;
    @TestVisible private static Id lastChainedProcessorId;

    /** Email: starts the chain for the files of one email (one job at a time). */
    public static void startEmailChain(Id firstServiceId) {
        if (firstServiceId == null) return;
        if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) return; // the hourly job picks it up
        System.enqueueJob(new IntakeRouter(firstServiceId, true));
    }

    /**
     * Email: after one file was identified, identify the next file of the same email; when all are identified,
     * start creating records for the first queued file (IntakeProcessor then does the rest one after another).
     */
    @TestVisible
    private static void continueEmailChain(Id currentId) {
        List<Service__c> cur = [SELECT Upload_Batch__c FROM Service__c WHERE Id = :currentId];
        if (cur.isEmpty() || String.isBlank(cur[0].Upload_Batch__c)) return;
        String batch = cur[0].Upload_Batch__c;
        List<Service__c> nextNew = [
            SELECT Id FROM Service__c
            WHERE Upload_Batch__c = :batch AND Status__c = :STATUS_NEW AND Id != :currentId
            ORDER BY CreatedDate ASC, Name ASC LIMIT 1
        ];
        if (!nextNew.isEmpty()) {
            lastChainedRouterId = nextNew[0].Id;
            if (!Test.isRunningTest()) System.enqueueJob(new IntakeRouter(nextNew[0].Id, true));
            return;
        }
        List<Service__c> firstQueued = [
            SELECT Id FROM Service__c
            WHERE Upload_Batch__c = :batch AND Status__c = 'Queued'
            ORDER BY CreatedDate ASC, Name ASC LIMIT 1
        ];
        if (!firstQueued.isEmpty()) {
            lastChainedProcessorId = firstQueued[0].Id;
            if (!Test.isRunningTest()) System.enqueueJob(new IntakeProcessor(firstQueued[0].Id));
        }
    }

    // =====================================================================
    // 1. Router
    // =====================================================================

    /** Enqueues one router job per record while queueable room remains; the hourly job picks up any that did not fit. */
    public static void start(List<Id> serviceIds) {
        for (Id sid : serviceIds) {
            if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) break;
            System.enqueueJob(new IntakeRouter(sid));
        }
    }

    /** Word files up to this size get a text copy when the AI cannot read them (larger ones: heap safety). */
    @TestVisible private static Integer textCopyMaxBytes = 8 * 1024 * 1024;
    @TestVisible private static Id lastTextCopyFor;

    public void execute(QueueableContext ctx) {
        RouterFinalizer fin = new RouterFinalizer(serviceId, emailChain);
        System.attachFinalizer(fin);

        List<Service__c> svcs = [
            SELECT Id, Name, Status__c, Requested_Type__c, Detected_Type__c, Source_Channel__c, AI_Waiting_Since__c
            FROM Service__c WHERE Id = :serviceId
        ];
        // Only one run per record: anything not New was already handled
        if (svcs.isEmpty() || svcs[0].Status__c != STATUS_NEW) return;
        Service__c svc = svcs[0];
        Boolean email = svc.Source_Channel__c == EMAIL_CHANNEL;
        // Email text of an email that also has files: it is only used when it is a job description
        Boolean jdOnly = email && svc.Requested_Type__c == IntakeController.TYPE_JD && svc.Detected_Type__c == null;

        ContentVersion file = IntakeProcessor.latestFile(serviceId);
        if (file == null) {
            finish(svc, 'Failed', 'No file was found on this intake record.');
            return;
        }
        // A locked PDF is detected only when the AI could not read it (below), so a readable PDF that merely restricts
        // printing or copying is still processed (02-12-2026: restored the 30-11-2026 behaviour, IntakeFileCheck).

        // P12 (07-12-2026): email intakes use the shared services (AiService, FileTextService) when the Intake Setting
        // "Shared Services Email" is on. Same templates, inputs, checks and messages; off = the code below as before.
        Boolean shared = email && getSettings().sharedServicesEmail;
        // P10 (08-12-2026): AI fallback for email intakes when the Intake Setting "AI Fallback Email" is on
        Boolean fallback = email && getSettings().aiFallbackEmail;

        // Outage pause: after repeated temporary AI failures the file waits (no AI call) and the hourly job retries it
        if (fallback && AiService.isPaused(getSettings().aiPauseMinutes)) {
            waitForAi(svc, 'the AI service is paused for a few minutes after repeated failures');
            return;
        }

        // AI call first, before any DML in this transaction
        Classification c;
        try {
            c = classify(file.ContentDocumentId, shared);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'IntakeRouter', 'classify');
            // A password-protected PDF can never be read: say so and do not retry it (30-11-2026)
            if (shared ? FileTextService.isLockedPdf(file) : IntakeFileCheck.isLockedPdf(file)) {
                svc.Detected_Type__c = 'Other';
                finish(svc, 'Rejected', PASSWORD_PDF_MESSAGE);
                return;
            }
            if (fallback) {
                handleAiFailure(svc, file, fin, shared, jdOnly, e);
                return;
            }
            finish(svc, 'Failed', 'The AI service could not identify the file: ' + e.getMessage() + ' It will be retried automatically.');
            return;
        }

        // A Word file the AI could not read (empty, or read too early) gets a PDF text copy and is read again.
        // Same text copy as IntakeProcessor (Srimathi, 27-11-2026), which then reads the copy and links the original file.
        Boolean understood = c.documentType == IntakeController.TYPE_RESUME || c.documentType == IntakeController.TYPE_JD;
        if (!jdOnly && !understood && needsTextCopy(file) && addTextCopyAndRetry(svc, file, fin, shared)) return;

        Boolean strictExplicitType = (!email && String.isNotBlank(svc.Requested_Type__c));
        String why = String.isBlank(c.reason) ? '' : ' (' + c.reason + ')';
        if (jdOnly && c.documentType != IntakeController.TYPE_JD) {
            svc.Detected_Type__c = 'Other';
            finish(svc, 'Rejected', 'The email text is not a job description' + why
                + '. The attached files are processed separately. Nothing was created from the email text.');
        } else if (strictExplicitType
                && (c.documentType == IntakeController.TYPE_RESUME || c.documentType == IntakeController.TYPE_JD)
                && c.documentType != svc.Requested_Type__c) {
            svc.Detected_Type__c = c.documentType;
            svc.File_Checksum__c = null;
            finish(svc, 'Rejected', 'You sent a ' + c.documentType + ', but you have ' + svc.Requested_Type__c
                + ' selected' + why + '. Nothing was created.');
        } else if (c.documentType == IntakeController.TYPE_RESUME || c.documentType == IntakeController.TYPE_JD) {
            svc.Requested_Type__c = c.documentType;
            svc.Detected_Type__c = c.documentType;
            svc.Status__c = 'Queued';
            svc.Status_Message__c = 'Identified as ' + c.documentType + why + '. Creating records...';
            update svc;
            // Email chain: records are created after all files of the email are identified (finalizer).
            // Email retry of one file: process only this file, without starting a second chain.
            if (!Test.isRunningTest() && !emailChain) {
                System.enqueueJob(email ? new IntakeProcessor(svc.Id, false) : new IntakeProcessor(svc.Id));
            }
        } else if (shared ? FileTextService.isLockedPdf(file) : IntakeFileCheck.isLockedPdf(file)) {
            // the AI found nothing because the PDF is password-protected: tell the sender exactly that (30-11-2026)
            svc.Detected_Type__c = 'Other';
            finish(svc, 'Rejected', PASSWORD_PDF_MESSAGE);
        } else {
            svc.Detected_Type__c = 'Other';
            finish(svc, 'Rejected', 'This file is not a resume or a job description' + why + '.'
                + (email ? ' If it is a resume or job description that was scanned or is password-protected, '
                    + 'please send it as a text-based PDF or DOCX.' : '')
                + ' Nothing was created.');
        }
    }

    /** A Word file (not already a text copy) small enough to read in Apex. */
    @TestVisible
    private static Boolean needsTextCopy(ContentVersion f) {
        return f != null && f.FileExtension != null && f.FileExtension.equalsIgnoreCase('docx')
            && !IntakeProcessor.isTextCopy(f) && f.ContentSize != null && f.ContentSize <= textCopyMaxBytes;
    }

    /**
     * Reads the Word file's text in Apex (DocxText), saves it as a PDF text copy on the intake and identifies the
     * intake again in a new job (the AI then reads the copy). False when no text could be read: normal result follows.
     */
    private Boolean addTextCopyAndRetry(Service__c svc, ContentVersion file, RouterFinalizer fin, Boolean shared) {
        try {
            if (shared) {
                // P12: the same steps in FileTextService (loop guard, Word text, 50-character minimum, PDF or .txt copy)
                if (!FileTextService.createTextCopy(svc.Id, file, 50)) return false;
            } else {
                // never a second copy for the same intake (loop guard)
                String copyPattern = '%' + IntakeProcessor.TEXT_COPY_SUFFIX;
                if ([SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :svc.Id
                     AND ContentDocument.Title LIKE :copyPattern] > 0) return false;
                List<ContentVersion> data = [SELECT VersionData FROM ContentVersion WHERE Id = :file.Id];
                String text = data.isEmpty() ? null : DocxText.extract(data[0].VersionData);
                data = null;
                if (String.isBlank(text) || text.length() < 50) return false;
                String title = (file.Title == null ? 'Document' : file.Title).left(200) + IntakeProcessor.TEXT_COPY_SUFFIX;
                Blob pdf = parseEmail.bodyAsPdf(null, text);
                insert new ContentVersion(
                    Title = title,
                    PathOnClient = title + (pdf != null ? '.pdf' : '.txt'),
                    VersionData = pdf != null ? pdf : Blob.valueOf(text),
                    FirstPublishLocationId = svc.Id
                );
            }
            svc.Status_Message__c = 'The AI could not read this Word file directly, so a text copy of it is being read. Please wait.';
            update svc;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'IntakeRouter', 'addTextCopy');
            return false;
        }
        // this file is not finished yet: the new job identifies it, then continues with the email's next file
        fin.skipChain = true;
        lastTextCopyFor = svc.Id;
        if (!Test.isRunningTest()) System.enqueueJob(new IntakeRouter(svc.Id, emailChain));
        return true;
    }

    // =====================================================================
    // P10 Fallback for intake (08-12-2026), email, behind Intake Setting "AI Fallback Email"
    // =====================================================================

    /** Message start of an intake that waits for the AI service (the hourly job retries it). */
    public static final String WAITING_FOR_AI_PREFIX = 'Waiting for the AI service';

    @TestVisible private static Integer setupAlertsSent = 0;
    @TestVisible private static String mockErrorInTests;

    /**
     * The AI call failed (and the file is not a locked PDF):
     *   file problem  -> a Word file gets a text copy; anything else is rejected at once (no pointless retries);
     *   setup problem -> waits like a temporary failure, and the team is told once per hour;
     *   temporary     -> waits; the hourly job retries it without using up the normal retries.
     */
    private void handleAiFailure(Service__c svc, ContentVersion file, RouterFinalizer fin, Boolean shared, Boolean jdOnly, Exception e) {
        String kind = AiService.errorKind(e);
        if (kind == AiService.KIND_FILE) {
            AiService.recordFailure(e, kind);
            if (!jdOnly && needsTextCopy(file) && addTextCopyAndRetry(svc, file, fin, shared)) return;
            svc.Detected_Type__c = 'Other';
            finish(svc, 'Rejected', 'This file could not be read by the AI service (' + String.valueOf(e.getMessage()).left(200)
                + '). Please send it again as a text-based PDF or DOCX. Nothing was created.');
            return;
        }
        Boolean alertDue = kind == AiService.KIND_SETUP && AiService.setupAlertDue();
        AiService.recordFailure(e, kind);
        if (alertDue) notifySetupProblem(e);
        waitForAi(svc, String.valueOf(e.getMessage()));
    }

    /** Marks the intake as waiting for the AI service (status Failed, so the hourly job picks it up). */
    @TestVisible
    private static void waitForAi(Service__c svc, String reason) {
        svc.Status__c = 'Failed';
        if (svc.AI_Waiting_Since__c == null) svc.AI_Waiting_Since__c = Datetime.now();
        svc.Status_Message__c = (WAITING_FOR_AI_PREFIX + ' (' + (reason == null ? 'no answer' : reason.left(300))
            + '). It will be retried automatically.').left(32000);
        update svc;
    }

    /** One email to the failure-alert addresses: Einstein is not usable for the user running the intake. */
    private static void notifySetupProblem(Exception e) {
        Settings cfg = getSettings();
        if (cfg.failureAlertEmails == null || cfg.failureAlertEmails.isEmpty()) return;
        if (Test.isRunningTest()) { setupAlertsSent++; return; }
        try {
            Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
            m.setToAddresses(cfg.failureAlertEmails);
            m.setSubject('Email intake: the AI service is not available (setup)');
            m.setPlainTextBody('The AI service (Einstein) refused a request because of its setup, so email files are waiting.\n\n'
                + 'Error: ' + e.getMessage() + '\nUser running the intake: ' + UserInfo.getName() + ' (' + UserInfo.getUserName() + ')\n\n'
                + 'Please check that Einstein / Prompt Builder is enabled and that this user has access to the prompt templates. '
                + 'The waiting files are retried automatically every hour once it works again. '
                + 'You get this message at most once an hour.\n\nThis is an automated message from Salesforce.');
            m.setSaveAsActivity(false);
            m.setUseSignature(false);
            if (String.isNotBlank(cfg.acknowledgementFromAddress)) {
                List<OrgWideEmailAddress> o = [SELECT Id FROM OrgWideEmailAddress WHERE Address = :cfg.acknowledgementFromAddress LIMIT 1];
                if (!o.isEmpty()) m.setOrgWideEmailAddressId(o[0].Id);
            }
            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ m }, false);
        } catch (Exception ex) {
            UtilityClass.createElog(ex, 'IntakeRouter', 'notifySetupProblem');
        }
    }

    private static void finish(Service__c svc, String status, String message) {
        svc.Status__c = status;
        svc.Status_Message__c = message == null ? null : message.left(32000);
        update svc;
    }

    /**
     * Detects standard PDF password encryption (/Encrypt + /Standard or /V /O /U dictionary keys)
     * within safe Apex heap headroom. Returns false on non-PDF or oversized blobs.
     */
    public static Boolean isPasswordProtectedPdf(Blob pdfBytes) {
        if (pdfBytes == null || pdfBytes.size() == 0) return false;
        if (((Long) pdfBytes.size() * 2) + Limits.getHeapSize() + 1500000L >= Limits.getLimitHeapSize()) {
            return false;
        }
        String hx = EncodingUtil.convertToHex(pdfBytes);
        Boolean hasEncrypt = hx.contains('2f456e6372797074') || hx.contains('2f656e6372797074');
        if (!hasEncrypt) return false;
        return hx.contains('5374616e64617264') || hx.contains('2f5620') || hx.contains('2f4f20') || hx.contains('2f5520');
    }

    /** Overload checking an already-saved ContentVersion if it is a PDF within safe heap limits. */
    public static Boolean isPasswordProtectedPdfVersion(ContentVersion file) {
        if (file == null || file.Id == null || file.FileExtension == null || !file.FileExtension.equalsIgnoreCase('pdf')) {
            return false;
        }
        Integer sz = file.ContentSize == null ? 0 : file.ContentSize;
        if (((Long) sz * 3) + Limits.getHeapSize() + 1500000L >= Limits.getLimitHeapSize()) {
            return false;
        }
        List<ContentVersion> data = [SELECT VersionData FROM ContentVersion WHERE Id = :file.Id LIMIT 1];
        return !data.isEmpty() && isPasswordProtectedPdf(data[0].VersionData);
    }

    /**
     * Marks the record Failed if the job died with an uncatchable error (limits, timeouts).
     * Email chain: then moves on to the next file of the same email, whatever happened to this one.
     */
    public class RouterFinalizer implements Finalizer {
        private Id serviceId;
        private Boolean emailChain = false;
        /** Set when the same record is identified again in a new job (text copy): do not move on yet. */
        public Boolean skipChain = false;
        public RouterFinalizer(Id serviceId) { this.serviceId = serviceId; }
        public RouterFinalizer(Id serviceId, Boolean emailChain) {
            this.serviceId = serviceId;
            this.emailChain = emailChain == true;
        }
        public void execute(FinalizerContext ctx) {
            if (ctx.getResult() != ParentJobResult.SUCCESS) markFailed(serviceId, ctx.getException());
            if (!emailChain || (skipChain && ctx.getResult() == ParentJobResult.SUCCESS)) return;
            try {
                continueEmailChain(serviceId);
            } catch (Exception e) {
                UtilityClass.createElog(e, 'IntakeRouter', 'continueEmailChain');
            }
        }
    }

    @TestVisible
    private static void markFailed(Id serviceId, Exception ex) {
        UtilityClass.createElog(ex, 'IntakeRouter', 'finalizer');
        List<Service__c> svcs = [SELECT Id, Status__c FROM Service__c WHERE Id = :serviceId];
        if (svcs.isEmpty() || svcs[0].Status__c != STATUS_NEW) return;
        svcs[0].Status__c = 'Failed';
        svcs[0].Status_Message__c = ('Processing stopped unexpectedly' + (ex != null ? ': ' + ex.getMessage() : '.')
            + ' It will be retried automatically.').left(32000);
        update svcs[0];
    }

    // =====================================================================
    // 2. Classifier
    // =====================================================================

    public class Classification {
        public String documentType;   // 'Resume', 'Job Description' or 'Other'
        public String reason;
        public Decimal confidence;
        public String raw;
    }

    /**
     * Sends the file itself to the Intake_Document_Classifier prompt. The decision is based on the
     * file content, not on its name. Throws when the AI call fails or its answer cannot be read,
     * so the caller can mark the record Failed (retryable).
     */
    public static Classification classify(Id contentDocumentId) {
        return classify(contentDocumentId, false);
    }

    /** useShared = true: the AI call goes through AiService (P12); the request and the reading of the answer are the same. */
    public static Classification classify(Id contentDocumentId, Boolean useShared) {
        if (contentDocumentId == null) throw new IllegalArgumentException('No file was given to the classifier.');
        // tests only: simulate an error coming back from Einstein (P10)
        if (Test.isRunningTest() && mockErrorInTests != null) throw new CalloutException(mockErrorInTests);

        String text;
        if (useShared == true) {
            AiService.Request r = new AiService.Request(TEMPLATE)
                .input('Input:File', AiService.fileInput(contentDocumentId));
            r.emptyMessage = 'The file classifier returned an empty response.';
            r.mock = mockResponse;
            r.source = 'IntakeRouter';
            text = AiService.call(r);
        } else {
            ConnectApi.WrappedValue fileValue = new ConnectApi.WrappedValue();
            fileValue.value = new Map<String, String>{ 'id' => contentDocumentId, 'type' => 'ContentDocument' };
            ConnectApi.EinsteinPromptTemplateGenerationsInput input = new ConnectApi.EinsteinPromptTemplateGenerationsInput();
            input.inputParams = new Map<String, ConnectApi.WrappedValue>{ 'Input:File' => fileValue };
            input.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
            input.isPreview = false;

            ConnectApi.EinsteinPromptTemplateGenerationsRepresentation output = Test.isRunningTest()
                ? CandidateCreationPrompt.fakeOutput(mockResponse)
                : ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate(TEMPLATE, input);
            text = CandidateCreationPrompt.textOf(output, 'The file classifier returned an empty response.');
        }

        Map<String, Object> parsed = AiJson.parse(text);
        if (parsed == null) throw new CalloutException('The file classifier response could not be read.');

        Classification r = new Classification();
        r.raw = text;
        String t = AiJson.documentType(text);
        r.documentType = (t == 'Resume' || t == 'Job Description') ? t : 'Other';
        r.reason = AiJson.str(parsed, 'reason');
        if (r.reason != null) r.reason = r.reason.left(200);
        r.confidence = AiJson.toNumber(parsed.get('confidence'));
        return r;
    }

    // =====================================================================
    // 3. Hourly retry job
    // =====================================================================

    /** Hourly schedule entry point. (A Queueable class cannot also be Schedulable, so it is an inner class.) */
    public class RetryJob implements Schedulable {
        public void execute(SchedulableContext sc) {
            runRetry();
        }
    }

    /** Returns how many records were restarted. Rejected and Duplicate records are final and never retried. */
    public static Integer runRetry() {
        Settings cfg = getSettings();
        if (!cfg.enabled) return 0;

        Datetime since = Datetime.now().addDays(-cfg.retryLookbackDays);
        Datetime stuckBefore = Datetime.now().addMinutes(-(stuckMinutes != null ? stuckMinutes : cfg.stuckMinutes));
        Decimal maxRetries = cfg.maxRetries;
        Set<String> channels = cfg.retryChannels;
        Integer batchLimit = cfg.retryBatchSize;

        // P10: email intakes waiting for the AI service are retried every run, without using up the normal retries,
        // until AI Wait Hours have passed (only when the Intake Setting "AI Fallback Email" is on)
        Boolean fallback = cfg.aiFallbackEmail;
        Datetime waitStart = Datetime.now().addHours(-cfg.aiWaitHours);
        Boolean paused = fallback && AiService.isPaused(cfg.aiPauseMinutes);

        List<Service__c> candidates = [
            SELECT Id, Name, EmailFrom__c, Status__c, Requested_Type__c, Retry_Count__c, Status_Message__c, Source_Channel__c,
                   Detected_Type__c, AI_Waiting_Since__c
            FROM Service__c
            WHERE Source_Channel__c IN :channels
              AND CreatedDate >= :since
              AND (
                    (Status__c = 'Failed' AND (Retry_Count__c = null OR Retry_Count__c < :maxRetries))
                 OR (Status__c = 'Failed' AND AI_Waiting_Since__c != null)
                 OR (Status__c IN ('New', 'Queued') AND LastModifiedDate < :stuckBefore)
              )
            ORDER BY CreatedDate ASC
            LIMIT :batchLimit
        ];

        List<Service__c> toUpdate = new List<Service__c>();
        List<Service__c> gaveUpWaiting = new List<Service__c>();
        List<Id> toRoute = new List<Id>();
        List<Id> toProcess = new List<Id>();
        Set<Id> emailIds = new Set<Id>();
        Integer room = Limits.getLimitQueueableJobs() - Limits.getQueueableJobs();

        for (Service__c s : candidates) {
            Decimal tries = s.Retry_Count__c == null ? 0 : s.Retry_Count__c;
            Boolean waiting = false;
            if (fallback && s.Source_Channel__c == EMAIL_CHANNEL && s.Status__c == 'Failed') {
                // an AI failure in the processing step (resume / JD reading) starts waiting too, unless it is a file problem
                if (s.AI_Waiting_Since__c == null && AiService.isAiFailureMessage(s.Status_Message__c)
                        && AiService.errorKindFromText(s.Status_Message__c) != AiService.KIND_FILE) {
                    s.AI_Waiting_Since__c = Datetime.now();
                }
                waiting = s.AI_Waiting_Since__c != null;
            }
            if (waiting) {
                if (s.AI_Waiting_Since__c < waitStart) {
                    // the AI service stayed unavailable for the whole waiting time: final
                    s.Retry_Count__c = Math.max(tries, maxRetries);
                    s.AI_Waiting_Since__c = null; // no longer waiting: final by the normal retry rule, never picked up again
                    s.Status_Message__c = ('The AI service was not available for ' + cfg.aiWaitHours + ' hours, so this file '
                        + 'could not be processed. Last message: ' + (s.Status_Message__c == null ? '' : s.Status_Message__c)).left(32000);
                    toUpdate.add(s);
                    gaveUpWaiting.add(s);
                    continue;
                }
                if (paused) {
                    // outage pause: keep waiting, nothing is sent to the AI this run (only saved if it just started waiting)
                    toUpdate.add(s);
                    continue;
                }
                if (room <= 0) break;
                room--;
                emailIds.add(s.Id);
                Boolean readyToProcess = String.isNotBlank(s.Requested_Type__c) && s.Detected_Type__c != null;
                String prevMsg = s.Status_Message__c == null ? '' : ' Previous message: ' + s.Status_Message__c;
                s.Status_Message__c = ('Trying again (waiting for the AI service since '
                    + s.AI_Waiting_Since__c.format('dd MMM yyyy HH:mm') + ').' + prevMsg).left(32000);
                if (readyToProcess) {
                    s.Status__c = 'Queued';
                    toProcess.add(s.Id);
                } else {
                    s.Status__c = STATUS_NEW;
                    toRoute.add(s.Id);
                }
                toUpdate.add(s);
                continue;
            }
            if (s.AI_Waiting_Since__c != null && tries >= maxRetries && s.Status__c == 'Failed') continue; // fallback switched off later
            if (tries >= maxRetries) {
                // stuck again after the last allowed retry: give up visibly
                s.Status__c = 'Failed';
                s.Status_Message__c = ('Gave up after ' + tries.intValue() + ' automatic retries. Last message: '
                    + (s.Status_Message__c == null ? '' : s.Status_Message__c)).left(32000);
                toUpdate.add(s);
                continue;
            }
            if (room <= 0) break;
            room--;
            Boolean email = s.Source_Channel__c == EMAIL_CHANNEL;
            if (email) emailIds.add(s.Id);
            // Email: the text of an email with files has a type before it is identified; it must be identified first
            Boolean identified = String.isNotBlank(s.Requested_Type__c)
                && (!email || s.Status__c == 'Queued' || s.Detected_Type__c != null);
            s.Retry_Count__c = tries + 1;
            String prev = s.Status_Message__c == null ? '' : ' Previous message: ' + s.Status_Message__c;
            s.Status_Message__c = ('Automatic retry ' + s.Retry_Count__c.intValue() + ' of ' + maxRetries.intValue() + '.' + prev).left(32000);
            if (identified) {
                s.Status__c = 'Queued';
                toProcess.add(s.Id);
            } else {
                s.Status__c = STATUS_NEW;
                toRoute.add(s.Id);
            }
            toUpdate.add(s);
        }

        if (!toUpdate.isEmpty()) update toUpdate;
        // the status stays Failed, so the update does not fire the failure alert: send it here
        if (!gaveUpWaiting.isEmpty()) {
            try {
                parseEmail.alertFinalFailures(gaveUpWaiting);
            } catch (Exception e) {
                UtilityClass.createElog(e, 'IntakeRouter', 'alertFinalFailures');
            }
        }
        if (!Test.isRunningTest()) {
            // Email: a retried file is processed on its own (no second chain next to a running one)
            for (Id i : toProcess) System.enqueueJob(emailIds.contains(i) ? new IntakeProcessor(i, false) : new IntakeProcessor(i));
            for (Id i : toRoute) System.enqueueJob(new IntakeRouter(i));
        }

        try {
            parseEmail.sendPendingAcknowledgements(since);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'IntakeRouter', 'sendPendingAcknowledgements');
        }
        return toProcess.size() + toRoute.size();
    }

    /** Schedules the job hourly (Intake Setting "Retry Run Minute", default 17). Safe to call twice: an existing schedule is kept. */
    public static Id scheduleHourly() {
        List<CronTrigger> existing = [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = :JOB_NAME LIMIT 1];
        if (!existing.isEmpty()) return existing[0].Id;
        return System.schedule(JOB_NAME, hourlyCron(getSettings().retryRunMinute), new RetryJob());
    }

    /** Cron expression for "every hour at this minute". */
    public static String hourlyCron(Integer minute) {
        Integer m = minute == null || minute < 0 || minute > 59 ? 17 : minute;
        return '0 ' + m + ' * * * ?';
    }

    // =====================================================================
    // 4. Settings
    // =====================================================================

    /** Intake_Setting__mdt (record "Default"). Every value has a safe default. */
    public class Settings {
        public Boolean enabled = true;
        public Set<String> retryChannels = new Set<String>{ 'Email' };
        public Set<String> allowedExtensions = new Set<String>{ 'pdf', 'docx' };
        public Integer maxFilesPerEmail = 10;
        public Integer maxFilesPerUpload = 10;
        public Integer maxUploadFileMb = 10;
        public Integer minBodyLength = 300;
        public Integer maxRetries = 2;
        public Boolean sendAcknowledgement = false;
        public Boolean restrictWhatsAppToInternal = true;
        public Set<String> acknowledgementDomains = new Set<String>();
        // Email only
        public Integer minBodyLengthWithFiles = 800;      // 0 = never read the text of an email that has files
        public Integer maxEmailFileMb = 10;               // 0 = no size limit
        public String acknowledgementFromAddress;         // Org-Wide Email Address used as sender (blank = running user)
        public List<String> failureAlertEmails = new List<String>(); // blank = no failure alert
        public Boolean restrictEmailToInternal = false;   // only active Salesforce users may send by email
        // Retry job and email file rules (Intake Configuration tab, 30-11-2026); defaults = the values used before
        public Integer retryLookbackDays = LOOKBACK_DAYS; // failed/stuck intakes older than this are not retried
        public Integer stuckMinutes = 60;                 // no progress for this long = stuck, restarted hourly
        public Integer retryBatchSize = 40;               // intakes looked at per hourly run
        public Integer retryRunMinute = 17;               // minute of the hour the retry job runs
        public Integer scannedImageMinKb = 150;           // email images from this size are treated as scanned documents
        public Integer forwardedEmailMaxMb = 6;           // forwarded .eml files above this are not opened
        public Boolean useCustomWording = false;          // acknowledgement / alert texts from Intake_Message__mdt
        public Boolean sharedServicesEmail = false;       // P12: email intakes use AiService / FileTextService (07-12-2026)
        public Boolean sharedServicesCreation = false;    // P12: resume / JD prompts and IntakeProcessor files (Srimathi)
        public Boolean sharedServicesWhatsApp = false;    // P12: WhatsApp locked-PDF check (Sathish)
        public Boolean sharedServicesMatching = false;    // P12: JobMatchJob and LinkedInScoreJob AI calls (Srimathi)
        public Boolean sharedServicesSearch = false;      // P12: DataAskService AI call (Srimathi)
        public Boolean aiFallbackEmail = false;           // P10: email intakes wait and retry when the AI service fails (08-12-2026)
        public Integer aiWaitHours = 24;                  // P10: how long a file waits for the AI service before it is final
        public Integer aiPauseMinutes = 10;               // P10: outage pause window (5 temporary failures in it = pause)

        /** True when the address belongs to one of the acknowledgement domains. */
        public Boolean canAcknowledge(String address) {
            if (!sendAcknowledgement || String.isBlank(address) || !address.contains('@')) return false;
            return acknowledgementDomains.contains(address.substringAfterLast('@').trim().toLowerCase());
        }
    }

    @TestVisible private static Settings cachedSettings;

    public static Settings getSettings() {
        if (cachedSettings != null) return cachedSettings;
        Settings s = new Settings();
        Intake_Setting__mdt rec = Intake_Setting__mdt.getInstance('Default');
        if (rec != null) {
            s.enabled = rec.Enabled__c;
            s.sendAcknowledgement = rec.Send_Acknowledgement__c;
            if (rec.Restrict_WhatsApp_To_Internal__c != null) s.restrictWhatsAppToInternal = rec.Restrict_WhatsApp_To_Internal__c;
            Set<String> channels = splitList(rec.Retry_Channels__c, false);
            if (!channels.isEmpty()) s.retryChannels = channels;
            Set<String> domains = splitList(rec.Acknowledgement_Domains__c, true);
            if (!domains.isEmpty()) s.acknowledgementDomains = domains;
            Set<String> exts = splitList(rec.Allowed_Extensions__c, true);
            if (!exts.isEmpty()) s.allowedExtensions = exts;
            if (rec.Max_Files_Per_Email__c != null && rec.Max_Files_Per_Email__c > 0) s.maxFilesPerEmail = rec.Max_Files_Per_Email__c.intValue();
            if (rec.Max_Files_Per_Upload__c != null && rec.Max_Files_Per_Upload__c > 0) s.maxFilesPerUpload = rec.Max_Files_Per_Upload__c.intValue();
            if (rec.Max_Upload_File_MB__c != null && rec.Max_Upload_File_MB__c > 0) s.maxUploadFileMb = rec.Max_Upload_File_MB__c.intValue();
            if (rec.Min_Body_Length__c != null && rec.Min_Body_Length__c >= 0) s.minBodyLength = rec.Min_Body_Length__c.intValue();
            if (rec.Max_Retries__c != null && rec.Max_Retries__c >= 0) s.maxRetries = rec.Max_Retries__c.intValue();
            if (rec.Min_Body_Length_With_Files__c != null && rec.Min_Body_Length_With_Files__c >= 0) {
                s.minBodyLengthWithFiles = rec.Min_Body_Length_With_Files__c.intValue();
            }
            if (rec.Max_Email_File_MB__c != null && rec.Max_Email_File_MB__c >= 0) s.maxEmailFileMb = rec.Max_Email_File_MB__c.intValue();
            if (String.isNotBlank(rec.Acknowledgement_From_Address__c)) s.acknowledgementFromAddress = rec.Acknowledgement_From_Address__c.trim();
            s.failureAlertEmails = new List<String>(splitList(rec.Failure_Alert_Emails__c, false));
            if (rec.Restrict_Email_To_Internal__c != null) s.restrictEmailToInternal = rec.Restrict_Email_To_Internal__c;
            if (rec.Retry_Lookback_Days__c != null && rec.Retry_Lookback_Days__c >= 1) s.retryLookbackDays = rec.Retry_Lookback_Days__c.intValue();
            if (rec.Stuck_Minutes__c != null && rec.Stuck_Minutes__c >= 15) s.stuckMinutes = rec.Stuck_Minutes__c.intValue();
            if (rec.Retry_Batch_Size__c != null && rec.Retry_Batch_Size__c >= 1 && rec.Retry_Batch_Size__c <= 200) {
                s.retryBatchSize = rec.Retry_Batch_Size__c.intValue();
            }
            if (rec.Retry_Run_Minute__c != null && rec.Retry_Run_Minute__c >= 0 && rec.Retry_Run_Minute__c <= 59) {
                s.retryRunMinute = rec.Retry_Run_Minute__c.intValue();
            }
            if (rec.Scanned_Image_Min_KB__c != null && rec.Scanned_Image_Min_KB__c >= 1) s.scannedImageMinKb = rec.Scanned_Image_Min_KB__c.intValue();
            if (rec.Forwarded_Email_Max_MB__c != null && rec.Forwarded_Email_Max_MB__c >= 1) s.forwardedEmailMaxMb = rec.Forwarded_Email_Max_MB__c.intValue();
            s.useCustomWording = rec.Use_Custom_Wording__c == true;
            s.sharedServicesEmail = rec.Shared_Services_Email__c == true;
            s.sharedServicesCreation = rec.Shared_Services_Creation__c == true;
            s.sharedServicesWhatsApp = rec.Shared_Services_WhatsApp__c == true;
            s.sharedServicesMatching = rec.Shared_Services_Matching__c == true;
            s.sharedServicesSearch = rec.Shared_Services_Search__c == true;
            s.aiFallbackEmail = rec.AI_Fallback_Email__c == true;
            if (rec.AI_Wait_Hours__c != null && rec.AI_Wait_Hours__c >= 1 && rec.AI_Wait_Hours__c <= 72) s.aiWaitHours = rec.AI_Wait_Hours__c.intValue();
            if (rec.AI_Pause_Minutes__c != null && rec.AI_Pause_Minutes__c >= 0 && rec.AI_Pause_Minutes__c <= 60) s.aiPauseMinutes = rec.AI_Pause_Minutes__c.intValue();
        }
        cachedSettings = s;
        return s;
    }

    private static Set<String> splitList(String raw, Boolean lower) {
        Set<String> out = new Set<String>();
        if (String.isBlank(raw)) return out;
        for (String p : raw.split('[,;]+')) {
            String v = p.trim();
            if (lower) v = v.toLowerCase().removeStart('.').removeStart('@');
            if (v != '') out.add(v);
        }
        return out;
    }
}