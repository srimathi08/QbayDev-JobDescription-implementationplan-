/**
 * Turns the JD_Prompt AI JSON into demand records: client Account, Opportunity and Job_Description__c.
 *
 * Rules
 *  - Client Account: matched on a normalized company name ("Infosys Ltd." = "infosys"),
 *    never on Candidate / Employee / Contractor Accounts. New clients get the Direct_Customers
 *    record type and Account_Type__c = Customer.
 *  - Opportunity (T-071, 26-11-2026): only OPEN Opportunities of that client created in the last 90 days are compared.
 *      Same requirement  = same role (normalized: "Sr. SFDC Dev" = "Senior Salesforce Developer") and the JD is
 *                          similar (50% of the words of role + responsibilities + skills + qualifications, or 60% of
 *                          the skills), or, when a role is missing on either side, 80% of those words.
 *                          -> the Opportunity is reused.
 *      Possible duplicate = same role but the text differs (the AI writes the text differently each time).
 *                          -> Qbay Home upload: the intake waits in Needs Review and the recruiter chooses
 *                             "Use existing" or "Create new" (jdDecision).
 *                          -> email / WhatsApp: a new Opportunity is created and the summary names the possible duplicate.
 *      Otherwise a new Resourcing Opportunity is created. Closed deals are never changed.
 *  - Re-using an Opportunity only fills empty fields; nothing is blanked.
 *  - Every number/date is parsed safely: a bad value leaves that field empty.
 */
public without sharing class JobDescriptionCreationController {

    public class Result {
        public Id accountId;
        public Id opportunityId;
        public Id jobDescriptionId;
        public List<String> legacy = new List<String>();
        public String summary;
    }

    private static final Set<String> PERSON_RTS = new Set<String>{ 'Candidates', 'Employee', 'Contractor' };
    private static final String TEMP_ACCOUNT = 'Temp Holding Account';
    private static final Set<String> COMPANY_SUFFIXES = new Set<String>{
        'pvt', 'private', 'ltd', 'limited', 'inc', 'incorporated', 'llc', 'llp', 'plc', 'corp', 'corporation', 'co', 'company', 'gmbh'
    };

    // =====================================================================
    // Legacy entry point (email / WhatsApp): returns [accountName, opportunityId, ...]
    // =====================================================================
    public static List<String> createJobDescriptions(String jsonText, Id jdSampleId) {
        Result r = process(jsonText, jdSampleId, false);
        return r.legacy.isEmpty() ? null : r.legacy;
    }

    // =====================================================================
    // Main entry point. strict = true for the UI upload.
    // =====================================================================
    public static Result process(String rawJson, Id serviceId, Boolean strict) {
        return process(rawJson, serviceId, strict, null);
    }

    /** Recruiter's answer to a possible duplicate JD (Qbay Home upload, Needs Review). */
    public static final String DECISION_EXISTING = 'existing';
    public static final String DECISION_NEW = 'new';
    public static final String POSSIBLE_DUPLICATE_PREFIX = 'Possible duplicate: ';
    public static final String CLIENT_NAME_NEEDED_PREFIX = 'Client name needed: ';

    /** True when the AI found real job content (not just a title copied from the file name). */
    public static Boolean hasJobContent(String rawJson) {
        Map<String, Object> parsed = AiJson.parse(rawJson);
        if (parsed == null) return false;
        for (Map<String, Object> w : AiJson.objList(parsed, 'jobs')) {
            Map<String, Object> jd = AiJson.obj(w, 'jobDescription');
            if (jd == null) continue;
            // 22-12-2026 (DEF-02): "Temp Holding Account" (or another placeholder) is the prompt's "no company" value,
            // not job content; before, an empty read of a Word file counted as a JD and skipped the text-copy re-read
            String company = AiJson.str(jd, 'companyName');
            if (isPlaceholderCompany(company)) company = null;
            if (company != null || AiJson.str(jd, 'responsibilities') != null || hasJobSignals(jd)) return true;
        }
        return false;
    }
    public static final String NOT_A_JD_MESSAGE = 'This file does not look like a resume or a job description: '
        + 'no company, skills, experience, qualifications or location were found. Nothing was created.';

    /**
     * @param jdDecision null = normal run; DECISION_EXISTING / DECISION_NEW = the recruiter's choice for a possible duplicate
     */
    public static Result process(String rawJson, Id serviceId, Boolean strict, String jdDecision) {
        Result res = new Result();
        Map<String, Object> parsed = AiJson.parse(rawJson);
        if (parsed == null) {
            if (strict) throw new IntakeProcessor.RejectException('The AI response could not be read for this file. Please check the file is a readable PDF or DOCX job description.');
            return res;
        }
        String docType = AiJson.documentType(rawJson);
        if (strict && docType == 'Resume') {
            throw new IntakeProcessor.RejectException('This file looks like a resume, not a Job Description. Please upload it as a Resume, or choose Auto-detect. Nothing was created.');
        }
        if (strict && docType == 'Other') {
            throw new IntakeProcessor.RejectException('This file does not look like a Job Description. Nothing was created. Please upload it as a Resume, or choose Auto-detect.');
        }

        List<Map<String, Object>> jdList = new List<Map<String, Object>>();
        for (Map<String, Object> w : AiJson.objList(parsed, 'jobs')) {
            Map<String, Object> jd = AiJson.obj(w, 'jobDescription');
            if (jd != null) jdList.add(jd);
        }
        if (jdList.isEmpty()) {
            if (strict) throw new IntakeProcessor.RejectException('No job description could be read from this file. Nothing was created.');
            return res;
        }

        // ---------- shared lookups (once) ----------
        Service__c svc = null;
        List<ContentDocumentLink> serviceFiles = new List<ContentDocumentLink>();
        String fileTitle = null;
        if (serviceId != null) {
            List<Service__c> svcs = [
                SELECT Id, Name, OwnerId, EmailFrom__c, WhatsappFrom__c,
                       Email_Body__c, Source_Channel__c, Client_Name__c
                FROM Service__c WHERE Id = :serviceId LIMIT 1
            ];
            if (!svcs.isEmpty()) svc = svcs[0];
            serviceFiles = new List<ContentDocumentLink>();
            for (ContentDocumentLink l : [
                SELECT ContentDocumentId, ContentDocument.Title, ContentDocument.FileExtension
                FROM ContentDocumentLink WHERE LinkedEntityId = :serviceId
            ]) {
                // the AI's text copy of a Word file is not linked to the Opportunity / JD
                if (l.ContentDocument.Title == null || !l.ContentDocument.Title.endsWith(IntakeProcessor.TEXT_COPY_SUFFIX)) serviceFiles.add(l);
            }
            if (!serviceFiles.isEmpty()) {
                fileTitle = serviceFiles[0].ContentDocument.Title;
                String ext = serviceFiles[0].ContentDocument.FileExtension;
                if (ext != null && !fileTitle.toLowerCase().endsWith('.' + ext.toLowerCase())) fileTitle += '.' + ext;
            }
        }
        Map<String, Decimal> rates = loadRates();
        Id ownerId = resolveOwner(svc);
        String source = sourceOf(svc);
        // Qbay Home uploads and WhatsApp intake can both ask the user for missing client name or duplicate JD choice
        Boolean askOnPossible = strict && jdDecision == null && svc != null
            && (svc.Source_Channel__c == IntakeProcessor.CHANNEL_UI || svc.Source_Channel__c == WhatsAppWebhook.CHANNEL);

        Id resourcingRt = rtId(Opportunity.SObjectType, 'Resourcing');
        Id clientRt = rtId(Account.SObjectType, 'Direct_Customers');

        Set<String> jobTypes = picklistValues(Opportunity.Job_type__c);
        Set<String> seniorities = picklistValues(Job_Description__c.Seniority__c);

        Integer queueableRoom = Limits.getLimitQueueableJobs() - Limits.getQueueableJobs();
        if (Test.isRunningTest() && System.isQueueable()) queueableRoom = 0; // tests cannot chain queueables
        List<Opportunity> needMatch = new List<Opportunity>();
        List<ContentDocumentLink> newLinks = new List<ContentDocumentLink>();
        List<String> summaries = new List<String>();

        // Fix 1 (14-12-2026): a file can hold several JDs. Before, every JD ran its own client / Opportunity / JD
        // queries and saves inside this loop. Now: (1) read every JD and check it (no database work), (2) look up
        // the clients and their open Opportunities once, (3) decide every Opportunity in memory, (4) save once.
        // Same rules and same records as before; a reject or possible-duplicate question now comes before anything
        // is saved, so "Nothing was created" is always true.

        // ---------- 1. read and check every JD (no database work) ----------
        List<JdPlan> plans = new List<JdPlan>();
        for (Map<String, Object> jd : jdList) {
            // ---------- company ----------
            String companyName = AiJson.str(jd, 'companyName');
            if (isPlaceholderCompany(companyName)) companyName = null;
            if (companyName == null && strict && !hasJobSignals(jd)) {
                // e.g. a report or meeting notes that the AI called a JD: say so, not "no company name"
                throw new IntakeProcessor.RejectException(NOT_A_JD_MESSAGE);
            }
            // The JD names no company: use the client name the recruiter typed on the upload screen, if any
            if (companyName == null && svc != null && String.isNotBlank(svc.Client_Name__c)
                    && !svc.Client_Name__c.trim().equalsIgnoreCase(TEMP_ACCOUNT)) {
                companyName = svc.Client_Name__c.trim();
            }
            if (companyName == null && askOnPossible) {
                // Qbay Home: ask the recruiter for the client name instead of rejecting (27-11-2026)
                String jdTitle = AiJson.str(jd, 'title');
                throw new IntakeProcessor.NeedsCompanyException(CLIENT_NAME_NEEDED_PREFIX
                    + 'no company name was found in this job description' + (jdTitle == null ? '' : ' ("' + jdTitle + '")')
                    + '. Type the client name and click Continue. The details already read from the file are reused, so no new AI call is made.');
            }
            if (companyName == null) {
                if (strict) throw new IntakeProcessor.RejectException('No company name was found in the Job Description. '
                    + (svc != null && svc.Source_Channel__c == IntakeProcessor.CHANNEL_UI
                        ? 'Please type the client name in the Client name box (or add it to the JD) and upload again.'
                        : 'Please add the client name to the JD and upload again.')
                    + ' Nothing was created.');
                companyName = TEMP_ACCOUNT; // legacy behaviour for email / WhatsApp
            }

            // ---------- JD values ----------
            JdPlan p = new JdPlan();
            p.jd = jd;
            p.companyName = companyName;
            p.role = AiJson.str(jd, 'opportunityName');
            if (p.role == null) p.role = AiJson.str(jd, 'title');
            p.title = AiJson.str(jd, 'title');
            if (p.title == null) p.title = p.role;
            p.responsibilities = AiJson.str(jd, 'responsibilities');
            p.skills = AiJson.str(jd, 'skillsRequired');
            p.prefLocation = AiJson.str(jd, 'preferredLocation');
            p.otherLocation = AiJson.str(jd, 'otherLocation');
            p.qualifications = AiJson.str(jd, 'qualifications');
            p.duration = AiJson.str(jd, 'duration');
            p.experience = AiJson.toNumber(jd.get('experience'));
            p.resources = AiJson.toNumber(jd.get('ar'));
            p.startDate = AiJson.toDate(jd.get('opportunityStartDate'));
            p.closeDate = AiJson.toDate(jd.get('opportunityCloseDate'));
            p.jobType = matchPicklist(AiJson.str(jd, 'jobType'), jobTypes);
            p.seniority = matchPicklist(AiJson.str(jd, 'seniority'), seniorities);
            plans.add(p);
        }

        // ---------- 2. clients and their open Opportunities: one lookup each ----------
        List<String> companyNames = new List<String>();
        for (JdPlan p : plans) companyNames.add(p.companyName);
        Map<String, Account> clientByKey = findOrCreateClients(companyNames, clientRt, ownerId);
        Set<Id> clientIds = new Set<Id>();
        for (JdPlan p : plans) {
            p.client = clientByKey.get(normalizeCompany(p.companyName));
            clientIds.add(p.client.Id);
        }
        Map<Id, List<Opportunity>> openOppsByClient = openOpportunities(clientIds);

        // ---------- 3. decide every Opportunity in memory (same rules as before) ----------
        List<OppSlot> slots = new List<OppSlot>();
        for (JdPlan p : plans) {
            List<Opportunity> candidates = openOppsByClient.get(p.client.Id);
            OppMatch match = findSameOpenOpportunity(candidates, p.role, p.responsibilities, p.skills, p.qualifications);
            Opportunity opp = null;
            if (match != null && match.same) {
                opp = match.opp;
            } else if (match != null) {
                if (jdDecision == DECISION_EXISTING) {
                    opp = match.opp;
                } else if (jdDecision != DECISION_NEW) {
                    String createdOn = match.opp.CreatedDate == null ? '' : ' on ' + match.opp.CreatedDate.format('dd MMM yyyy');
                    if (askOnPossible) {
                        IntakeProcessor.PossibleDuplicateJdException pd = new IntakeProcessor.PossibleDuplicateJdException(
                            POSSIBLE_DUPLICATE_PREFIX + 'the open Opportunity "' + match.opp.Name + '" for ' + p.client.Name
                            + ' has the same role and was created' + createdOn + '. The job text differs, so it may be the same '
                            + 'requirement or a new one. Choose "Use existing Opportunity" or "Create new Opportunity".');
                        pd.opportunityId = match.opp.Id;
                        pd.accountId = p.client.Id;
                        throw pd;
                    }
                    p.possibleNote = ' Possible duplicate of the open Opportunity "' + match.opp.Name + '" created' + createdOn
                        + ' (same role); please check and merge if it is the same requirement.';
                }
            }
            OppSlot slot = opp == null ? null : slotOf(slots, opp);
            if (slot == null) {
                slot = new OppSlot();
                if (opp == null) {
                    opp = new Opportunity(
                        AccountId = p.client.Id,
                        Name = (p.role != null ? p.role : p.companyName + ' - ' + Date.today().format()).left(120),
                        StageName = 'Discovery',
                        CloseDate = p.closeDate != null && p.closeDate >= Date.today() ? p.closeDate : Date.today().addMonths(1),
                        OwnerId = ownerId,
                        Date_Received__c = Date.today()
                    );
                    if (resourcingRt != null) opp.RecordTypeId = resourcingRt;
                    slot.isNew = true;
                    p.createdOpp = true;
                    // a later JD of the same file sees this job like it saw a saved one before (newest first)
                    if (candidates.isEmpty()) candidates.add(opp); else candidates.add(0, opp);
                }
                slot.opp = opp;
                slots.add(slot);
            }
            p.slot = slot;
            slot.plans.add(p);

            setIfBlank(opp, 'Role_Required__c', p.role);
            setIfBlank(opp, 'Skills_Required__c', p.skills);
            setIfBlank(opp, 'Job_Location__c', joinNonBlank(p.prefLocation, p.otherLocation));
            setIfBlank(opp, 'Job_Duration__c', p.duration == null ? null : p.duration.left(255));
            // Fix 10 (09-12-2026): keep the range ("2-4 years") on the job; the JD record keeps the lower bound as a number
            setIfBlank(opp, 'Experience_Required__c', experienceText(p.jd, p.experience));
            setIfBlank(opp, 'Resource_Needed__c', p.resources);
            setIfBlank(opp, 'Start_Date__c', p.startDate);
            setIfBlank(opp, 'Job_type__c', p.jobType);
            setIfBlank(opp, 'Required_Qualifications__c', p.qualifications);
            setIfBlank(opp, 'Source_Of_Requirement__c', source);
            setIfBlank(opp, 'Job_Description__c', p.responsibilities);
            if (svc != null) setIfBlank(opp, 'Source_Content__c', svc.Email_Body__c);
            applyBudget(opp, p.jd, p.responsibilities, p.qualifications, rates);
            applyReferral(opp, AiJson.str(p.jd, 'referralContact'));
        }

        // ---------- 4. save: Opportunities, JD records, links - once each ----------
        List<Opportunity> oppInserts = new List<Opportunity>();
        List<Opportunity> oppUpdates = new List<Opportunity>();
        Set<Id> jdIds = new Set<Id>();
        for (OppSlot slot : slots) {
            if (slot.isNew) oppInserts.add(slot.opp); else oppUpdates.add(slot.opp);
            if (slot.opp.JD_Lookup__c != null) jdIds.add(slot.opp.JD_Lookup__c);
        }
        if (!oppInserts.isEmpty()) insert oppInserts;
        if (!oppUpdates.isEmpty()) update oppUpdates;

        Map<Id, Job_Description__c> existingJds = new Map<Id, Job_Description__c>();
        if (!jdIds.isEmpty()) {
            existingJds = new Map<Id, Job_Description__c>([
                SELECT Id, Name, Company_Name__c, Key_Responsibilities__c, Preferred_Location__c, Other_Location__c,
                       Experience__c, Skills__c, AR__c, Job_Tagline__c, Seniority__c, Required_Qualifications__c,
                       FileName__c, Source_Service__c
                FROM Job_Description__c WHERE Id IN :jdIds
            ]);
        }
        List<Job_Description__c> jdInserts = new List<Job_Description__c>();
        List<Job_Description__c> jdUpdates = new List<Job_Description__c>();
        for (OppSlot slot : slots) {
            Opportunity opp = slot.opp;
            Job_Description__c jdRec = opp.JD_Lookup__c == null ? null : existingJds.get(opp.JD_Lookup__c);
            Boolean isNewJd = jdRec == null;
            if (isNewJd) {
                JdPlan first = slot.plans[0];
                jdRec = new Job_Description__c(
                    Opportunity__c = opp.Id,
                    Name = (first.title != null ? first.title : opp.Name).left(80),
                    Status__c = 'Draft'
                );
            }
            for (JdPlan p : slot.plans) {
                setIfBlank(jdRec, 'Company_Name__c', p.companyName);
                setIfBlank(jdRec, 'Key_Responsibilities__c', p.responsibilities);
                setIfBlank(jdRec, 'Preferred_Location__c', p.prefLocation == null ? null : p.prefLocation.left(250));
                setIfBlank(jdRec, 'Other_Location__c', p.otherLocation == null ? null : p.otherLocation.left(250));
                setIfBlank(jdRec, 'Experience__c', p.experience);
                setIfBlank(jdRec, 'Skills__c', p.skills);
                setIfBlank(jdRec, 'AR__c', p.resources);
                setIfBlank(jdRec, 'Job_Tagline__c', left(AiJson.str(p.jd, 'tagline'), 255));
                setIfBlank(jdRec, 'Seniority__c', p.seniority);
                setIfBlank(jdRec, 'Required_Qualifications__c', p.qualifications);
                setIfBlank(jdRec, 'FileName__c', left(fileTitle, 255));
                if (serviceId != null) setIfBlank(jdRec, 'Source_Service__c', serviceId);
            }
            slot.jdRec = jdRec;
            if (isNewJd) jdInserts.add(jdRec); else jdUpdates.add(jdRec);
        }
        if (!jdInserts.isEmpty()) insert jdInserts;
        if (!jdUpdates.isEmpty()) update jdUpdates;

        // ---------- link JD to opportunity, request matching once ----------
        List<Id> linkTargets = new List<Id>();
        for (OppSlot slot : slots) {
            Opportunity opp = slot.opp;
            Boolean oppChanged = false;
            if (opp.JD_Lookup__c != slot.jdRec.Id) { opp.JD_Lookup__c = slot.jdRec.Id; oppChanged = true; }
            if (opp.Generate_Match__c == null && String.isNotBlank(opp.Job_Description__c) && queueableRoom > 0) {
                // OpportunityTrigger enqueues one OpportunityMatchJob per opportunity
                opp.Generate_Match__c = 'Generate Match';
                queueableRoom--;
                oppChanged = true;
            }
            if (oppChanged) needMatch.add(opp);
            linkTargets.add(opp.Id);
            linkTargets.add(slot.jdRec.Id);
        }
        if (!needMatch.isEmpty()) update needMatch;

        // ---------- files: link the uploaded JD to the Opportunities and the JD records ----------
        if (!linkTargets.isEmpty()) newLinks.addAll(linksFor(serviceFiles, linkTargets));
        if (!newLinks.isEmpty()) insert newLinks;

        for (JdPlan p : plans) {
            Opportunity opp = p.slot.opp;
            if (res.opportunityId == null) {
                res.accountId = p.client.Id;
                res.opportunityId = opp.Id;
                res.jobDescriptionId = p.slot.jdRec.Id;
            }
            res.legacy.add(p.client.Name);
            res.legacy.add(String.valueOf(opp.Id));
            // 15-12-2026: no double full stop when the client name ends with one ("Pvt. Ltd.")
            summaries.add((p.createdOpp ? 'Created Opportunity ' : 'Updated open Opportunity ') + opp.Name + ' for ' + p.client.Name.removeEnd('.')
                + (p.possibleNote == null ? '' : '.' + p.possibleNote.removeEnd('.')));
        }

        res.summary = String.join(summaries, '. ') + '.';
        return res;
    }

    /** One JD of the file, read and checked before anything is saved (Fix 1, 14-12-2026). */
    private class JdPlan {
        public Map<String, Object> jd;
        public String companyName;
        public Account client;
        public String role, title, responsibilities, skills, prefLocation, otherLocation, qualifications, duration;
        public String jobType, seniority, possibleNote;
        public Decimal experience, resources;
        public Date startDate, closeDate;
        public Boolean createdOpp = false;
        public OppSlot slot;
    }

    /** One Opportunity to save; several JDs of the same file can land on the same one. */
    private class OppSlot {
        public Opportunity opp;
        public Boolean isNew = false;
        public Job_Description__c jdRec;
        public List<JdPlan> plans = new List<JdPlan>();
    }

    private static OppSlot slotOf(List<OppSlot> slots, Opportunity opp) {
        for (OppSlot s : slots) {
            if (s.opp === opp) return s;
        }
        return null;
    }

    // =====================================================================
    // Matching
    // =====================================================================

    @TestVisible
    private static String normalizeCompany(String name) {
        if (name == null) return '';
        List<String> kept = new List<String>();
        for (String w : name.toLowerCase().replaceAll('[^a-z0-9 ]', ' ').split('\\s+')) {
            if (w != '' && !COMPANY_SUFFIXES.contains(w)) kept.add(w);
        }
        return String.join(kept, ' ');
    }

    /**
     * Finds each client by its normalized company name (one query for all names of the file) and creates the ones
     * that are missing (one insert). Same rule as before: first non-person Account, oldest first, whose normalized
     * name is equal. Key of the map = normalizeCompany(name).
     */
    private static Map<String, Account> findOrCreateClients(List<String> companyNames, Id clientRt, Id ownerId) {
        Map<String, Account> out = new Map<String, Account>();
        Map<String, String> nameByKey = new Map<String, String>();
        Set<String> likeKeys = new Set<String>();
        for (String companyName : companyNames) {
            String norm = normalizeCompany(companyName);
            if (!nameByKey.containsKey(norm)) nameByKey.put(norm, companyName);
            String firstWord = norm.contains(' ') ? norm.substringBefore(' ') : norm;
            if (String.isBlank(firstWord)) firstWord = companyName;
            likeKeys.add(firstWord + '%');
        }
        List<String> likeList = new List<String>(likeKeys);
        Integer maxRows = Math.min(2000, 200 * likeKeys.size());
        for (Account a : [
            SELECT Id, Name, RecordType.DeveloperName FROM Account
            WHERE Name LIKE :likeList
            ORDER BY CreatedDate ASC LIMIT :maxRows
        ]) {
            if (a.RecordType != null && PERSON_RTS.contains(a.RecordType.DeveloperName)) continue;
            String key = normalizeCompany(a.Name);
            if (nameByKey.containsKey(key) && !out.containsKey(key)) out.put(key, a);
        }
        List<Account> toCreate = new List<Account>();
        for (String key : nameByKey.keySet()) {
            if (out.containsKey(key)) continue;
            Account acc = new Account(Name = nameByKey.get(key).left(255), Account_Type__c = 'Customer');
            if (clientRt != null) acc.RecordTypeId = clientRt;
            if (ownerId != null) acc.OwnerId = ownerId;
            toCreate.add(acc);
            out.put(key, acc);
        }
        if (!toCreate.isEmpty()) {
            Database.DMLOptions opts = new Database.DMLOptions();
            opts.DuplicateRuleHeader.allowSave = true;
            Database.insert(toCreate, opts);
        }
        return out;
    }

    /** Open Opportunities of the last 90 days per client, newest first, at most 50 per client (one query). */
    private static Map<Id, List<Opportunity>> openOpportunities(Set<Id> accountIds) {
        Map<Id, List<Opportunity>> out = new Map<Id, List<Opportunity>>();
        for (Id a : accountIds) out.put(a, new List<Opportunity>());
        Datetime since = Datetime.now().addDays(-90);
        Integer maxRows = Math.min(2000, 50 * Math.max(1, accountIds.size()));
        for (Opportunity o : [
            SELECT Id, Name, CreatedDate, AccountId, JD_Lookup__c, Job_Description__c, Role_Required__c, Skills_Required__c,
                   Experience_Required__c, Job_Location__c, Source_Content__c, Source_Of_Requirement__c,
                   StageName, Start_Date__c, Amount, Budget_In_JD__c, Currency_Mentioned_In_JD__c,
                   Original_Budget_Amount__c, Original_Currency__c, Job_Duration__c, Resource_Needed__c,
                   Job_type__c, Required_Qualifications__c, Generate_Match__c, Identified_Budget__c,
                   Referral_Contact__c, CloseDate
            FROM Opportunity
            WHERE AccountId IN :accountIds AND IsClosed = false AND CreatedDate >= :since
            ORDER BY CreatedDate DESC LIMIT :maxRows
        ]) {
            List<Opportunity> l = out.get(o.AccountId);
            if (l.size() < 50) l.add(o);
        }
        return out;
    }

    /** An open Opportunity of the same client: same = reuse it; not same = possible duplicate (same role, other text). */
    public class OppMatch {
        public Opportunity opp;
        public Boolean same = false;
        OppMatch(Opportunity opp, Boolean same) {
            this.opp = opp;
            this.same = same;
        }
    }

    @TestVisible private static final Decimal SAME_ROLE_TEXT_MIN = 0.5;
    @TestVisible private static final Decimal SAME_ROLE_SKILLS_MIN = 0.6;
    @TestVisible private static final Decimal NO_ROLE_TEXT_MIN = 0.8;

    private static final Pattern EXP_RANGE = Pattern.compile(
        '(?i)(\\d{1,2}(?:\\.\\d)?)\\s*(?:-|\u2013|\u2014|to)\\s*(\\d{1,2}(?:\\.\\d)?)\\s*\\+?\\s*(?:years?|yrs?)');

    /**
     * Fix 10 (09-12-2026): the JD prompt returns only the lower bound of an experience range ("2-4 years" -> 2).
     * Looks for the range in the AI answer itself (the experience value, then the other text values of the JD)
     * and keeps it as text, e.g. "2-4 years". Falls back to the number when no range with that lower bound is found.
     */
    @TestVisible
    private static String experienceText(Map<String, Object> jd, Decimal lower) {
        List<String> texts = new List<String>();
        if (jd != null) {
            if (jd.get('experience') != null) texts.add(String.valueOf(jd.get('experience')));
            for (String k : jd.keySet()) {
                Object v = jd.get(k);
                if (k != 'experience' && v instanceof String) texts.add((String) v);
            }
        }
        for (String t : texts) {
            Matcher m = EXP_RANGE.matcher(t);
            while (m.find()) {
                Decimal a = Decimal.valueOf(m.group(1));
                Decimal b = Decimal.valueOf(m.group(2));
                if (b > a && (lower == null || a == lower)) return (a.stripTrailingZeros().toPlainString() + '-' + b.stripTrailingZeros().toPlainString() + ' years');
            }
        }
        return lower == null ? null : lower.stripTrailingZeros().toPlainString();
    }

    /**
     * T-071. The AI writes the responsibilities in different words on every run, so text alone
     * cannot decide. The role (normalized) is the main key; the text and skills confirm it.
     */
    @TestVisible
    private static OppMatch findSameOpenOpportunity(List<Opportunity> candidates, String role, String jdText, String skills, String quals) {
        String newRole = roleKey(role);
        String newText = joinNonBlankAll(new List<String>{ role, jdText, skills, quals });
        if (newRole == '' && String.isBlank(newText)) return null;
        OppMatch possible = null;
        // candidates: open Opportunities of the client, newest first (openOpportunities + jobs created earlier in this file)
        for (Opportunity o : candidates) {
            String oldRole = roleKey(o.Role_Required__c);
            Boolean bothHaveRole = newRole != '' && oldRole != '';
            // Different roles are never the same requirement
            if (bothHaveRole && newRole != oldRole) continue;
            String oldText = joinNonBlankAll(new List<String>{
                o.Role_Required__c, o.Job_Description__c, o.Skills_Required__c, o.Required_Qualifications__c
            });
            Decimal textSim = similarity(newText, oldText);
            Boolean same = bothHaveRole
                ? (textSim >= SAME_ROLE_TEXT_MIN || skillSimilarity(skills, o.Skills_Required__c) >= SAME_ROLE_SKILLS_MIN)
                : textSim >= NO_ROLE_TEXT_MIN;
            if (same) return new OppMatch(o, true);
            if (bothHaveRole && possible == null) possible = new OppMatch(o, false); // newest first
        }
        return possible;
    }

    private static final Map<String, String> ROLE_WORDS = new Map<String, String>{
        'sr' => 'senior', 'snr' => 'senior', 'jr' => 'junior', 'jnr' => 'junior',
        'dev' => 'developer', 'developers' => 'developer', 'engg' => 'engineer', 'engr' => 'engineer', 'engineers' => 'engineer',
        'mgr' => 'manager', 'admin' => 'administrator', 'sfdc' => 'salesforce', 'sf' => 'salesforce',
        'consultants' => 'consultant', 'analysts' => 'analyst', 'architects' => 'architect', 'qa' => 'quality'
    };
    private static final Set<String> ROLE_FILLER = new Set<String>{
        'role', 'position', 'opening', 'openings', 'vacancy', 'requirement', 'hiring', 'urgent', 'job',
        'for', 'the', 'a', 'an', 'of', 'and', 'with', 'in', 'at', 'needed', 'required'
    };

    /** Role compared word by word, any order, common short forms expanded: "Sr. SFDC Dev" = "Senior Salesforce Developer". */
    @TestVisible
    private static String roleKey(String role) {
        if (String.isBlank(role)) return '';
        List<String> out = new List<String>();
        for (String w : normalizeText(role).split(' ')) {
            if (w == '') continue;
            String v = ROLE_WORDS.containsKey(w) ? ROLE_WORDS.get(w) : w;
            if (!ROLE_FILLER.contains(v) && !out.contains(v)) out.add(v);
        }
        out.sort();
        return String.join(out, ' ');
    }

    /** Overlap of the listed skills ("Apex, LWC, REST API"), 0..1. */
    @TestVisible
    private static Decimal skillSimilarity(String a, String b) {
        Set<String> s1 = skillSet(a), s2 = skillSet(b);
        if (s1.isEmpty() || s2.isEmpty()) return 0;
        Set<String> inter = new Set<String>(s1);
        inter.retainAll(s2);
        Set<String> uni = new Set<String>(s1);
        uni.addAll(s2);
        return Decimal.valueOf(inter.size()) / uni.size();
    }

    private static Set<String> skillSet(String s) {
        Set<String> out = new Set<String>();
        if (String.isBlank(s)) return out;
        for (String p : s.toLowerCase().split('[,;/|\\n]+|\\band\\b')) {
            String v = p.replaceAll('[^a-z0-9+#.]+', ' ').normalizeSpace();
            if (v != '') out.add(v);
        }
        return out;
    }

    /** A JD without a company still counts as a JD when it has at least one of these. */
    private static Boolean hasJobSignals(Map<String, Object> jd) {
        for (String k : new List<String>{ 'skillsRequired', 'experience', 'qualifications', 'seniority',
                'preferredLocation', 'otherLocation', 'jobType', 'duration' }) {
            if (AiJson.str(jd, k) != null) return true;
        }
        return false;
    }

    private static String joinNonBlankAll(List<String> parts) {
        List<String> kept = new List<String>();
        for (String p : parts) {
            if (String.isNotBlank(p)) kept.add(p);
        }
        return String.join(kept, ' ');
    }

    private static String normalizeText(String s) {
        return s == null ? '' : s.toLowerCase().replaceAll('[^a-z0-9]+', ' ').trim();
    }

    /** Jaccard similarity of the words longer than 3 letters (0..1). */
    @TestVisible
    private static Decimal similarity(String a, String b) {
        Set<String> s1 = words(a), s2 = words(b);
        if (s1.isEmpty() || s2.isEmpty()) return 0;
        Set<String> inter = new Set<String>(s1);
        inter.retainAll(s2);
        Set<String> uni = new Set<String>(s1);
        uni.addAll(s2);
        return Decimal.valueOf(inter.size()) / uni.size();
    }

    private static Set<String> words(String s) {
        Set<String> out = new Set<String>();
        for (String w : normalizeText(s).split(' ')) {
            if (w.length() > 3) out.add(w);
        }
        return out;
    }

    // =====================================================================
    // Budget, referral, owner, source
    // =====================================================================

    private static void applyBudget(Opportunity opp, Map<String, Object> jd, String resp, String quals, Map<String, Decimal> rates) {
        if (opp.Original_Budget_Amount__c != null) return; // already set earlier: keep it

        Decimal amount = null;
        String currencyCode = null;
        String budgetText = null;

        String budgetMentioned = AiJson.str(jd, 'budgetMentioned');
        String currencyMentioned = AiJson.str(jd, 'currencyMentioned');
        if (budgetMentioned != null) {
            amount = AiJson.toNumber(budgetMentioned);
            currencyCode = currencyMentioned != null ? currencyMentioned.split('[,\\s]')[0].toUpperCase() : null;
            budgetText = budgetMentioned + (currencyMentioned != null && !budgetMentioned.containsIgnoreCase(currencyMentioned) ? ' ' + currencyMentioned : '');
        } else {
            String text = (resp == null ? '' : resp) + ' ' + (quals == null ? '' : quals);
            Matcher m = Pattern.compile('(?i)([0-9][0-9,]*(?:\\.[0-9]+)?)\\s*(USD|OMR|EUR|GBP|INR|AED|SAR)').matcher(text);
            if (m.find()) {
                amount = Decimal.valueOf(m.group(1).replace(',', ''));
                currencyCode = m.group(2).toUpperCase();
                budgetText = m.group(0);
            }
        }
        if (amount != null) {
            opp.Original_Budget_Amount__c = amount;
            opp.Original_Currency__c = currencyCode;
            opp.Currency_Mentioned_In_JD__c = currencyCode;
            opp.Budget_In_JD__c = left(budgetText, 255);
            Decimal rate = currencyCode != null && rates.containsKey(currencyCode) ? rates.get(currencyCode) : null;
            if (rate != null) {
                opp.Amount = (amount * rate).setScale(2);
                if (Schema.SObjectType.Opportunity.fields.getMap().containsKey('CurrencyIsoCode')) opp.put('CurrencyIsoCode', 'INR');
            }
        }
        // opportunityAmount is given in Lakhs (INR)
        Decimal lakhs = AiJson.toNumber(jd.get('opportunityAmount'));
        if (lakhs != null && opp.Identified_Budget__c == null) opp.Identified_Budget__c = lakhs * 100000;
        opp.Budget_Confirmed__c = opp.Amount != null && opp.Amount > 0;
    }

    /**
     * Referral contact named in the JD. 15-12-2026 fix: only a Contact of the job's own client Account (the lookup
     * filter on Opportunity.Referral_Contact__c allows nothing else). Before, the name was looked up in the whole org,
     * so a candidate with the same name (e.g. "Arun Kumar", a Candidates Account) was picked and the save failed with
     * FIELD_FILTER_VALIDATION_EXCEPTION. No match on the client = left blank.
     */
    @TestVisible
    private static void applyReferral(Opportunity opp, String name) {
        if (name == null || opp.Referral_Contact__c != null || opp.AccountId == null) return;
        Id clientId = opp.AccountId;
        List<Contact> cs = [SELECT Id FROM Contact WHERE Name = :name AND AccountId = :clientId LIMIT 2];
        if (cs.size() == 1) opp.Referral_Contact__c = cs[0].Id; // only when unambiguous
    }

    /** Resolves the submitting Salesforce User from a Service__c record ID, falling back to UserInfo.getUserId(). */
    public static Id resolveOwner(Id serviceId) {
        if (serviceId == null) return UserInfo.getUserId();
        List<Service__c> svcs = [
            SELECT Id, OwnerId, EmailFrom__c, WhatsappFrom__c
            FROM Service__c WHERE Id = :serviceId LIMIT 1
        ];
        return svcs.isEmpty() ? UserInfo.getUserId() : resolveOwner(svcs[0]);
    }

    /** Resolves the submitting Salesforce User from a Service__c record, falling back to UserInfo.getUserId(). */
    public static Id resolveOwner(Service__c svc) {
        if (svc != null && String.isNotBlank(svc.EmailFrom__c)) {
            List<User> us = [
                SELECT Id FROM User
                WHERE Email = :svc.EmailFrom__c AND IsActive = true AND UserType = 'Standard'
                LIMIT 10
            ];
            if (!us.isEmpty()) {
                for (User u : us) {
                    if (u.Id == svc.OwnerId) return u.Id;
                }
                return us[0].Id;
            }
        }
        if (svc != null && String.isNotBlank(svc.WhatsappFrom__c)) {
            String p = AiJson.digitsOnly(svc.WhatsappFrom__c);
            if (p != null) {
                Id fallbackId = null;
                for (User u : [
                    SELECT Id, Phone, MobilePhone FROM User
                    WHERE IsActive = true AND UserType = 'Standard' AND (Phone != null OR MobilePhone != null)
                    LIMIT 2000
                ]) {
                    if (AiJson.digitsOnly(u.Phone) == p || AiJson.digitsOnly(u.MobilePhone) == p) {
                        if (u.Id == svc.OwnerId) return u.Id;
                        if (fallbackId == null) fallbackId = u.Id;
                    }
                }
                if (fallbackId != null) return fallbackId;
            }
        }
        if (svc != null && svc.OwnerId != null && svc.OwnerId.getSObjectType() == User.SObjectType) {
            List<User> owners = [
                SELECT Id FROM User
                WHERE Id = :svc.OwnerId AND IsActive = true AND UserType = 'Standard'
                LIMIT 1
            ];
            if (!owners.isEmpty()) return owners[0].Id;
        }
        return UserInfo.getUserId();
    }

    private static String sourceOf(Service__c svc) {
        if (svc == null) return null;
        if (String.isNotBlank(svc.EmailFrom__c)) return 'Email';
        if (String.isNotBlank(svc.WhatsappFrom__c)) return 'Whatsapp';
        if (svc.Source_Channel__c == 'UI Upload') return 'Qbay Home Upload';
        return null;
    }

    private static Map<String, Decimal> loadRates() {
        Map<String, Decimal> rates = new Map<String, Decimal>();
        for (Currency_Rates__mdt c : [SELECT Currency_Code__c, INR_Conversion_Rate__c FROM Currency_Rates__mdt]) {
            if (c.Currency_Code__c != null && c.INR_Conversion_Rate__c != null) {
                rates.put(c.Currency_Code__c.trim().toUpperCase(), c.INR_Conversion_Rate__c);
            }
        }
        if (rates.isEmpty()) {
            rates.put('INR', 1);
            rates.put('USD', 88.33);
            rates.put('OMR', 229.78);
            rates.put('EUR', 102.76);
            rates.put('GBP', 117.95);
        }
        return rates;
    }

    // =====================================================================
    // Small helpers
    // =====================================================================

    private static List<ContentDocumentLink> linksFor(List<ContentDocumentLink> files, List<Id> targets) {
        List<ContentDocumentLink> out = new List<ContentDocumentLink>();
        if (files.isEmpty()) return out;
        Set<Id> docIds = new Set<Id>();
        for (ContentDocumentLink f : files) docIds.add(f.ContentDocumentId);
        Set<String> existing = new Set<String>();
        for (ContentDocumentLink l : [
            SELECT ContentDocumentId, LinkedEntityId FROM ContentDocumentLink
            WHERE ContentDocumentId IN :docIds AND LinkedEntityId IN :targets
        ]) {
            existing.add(l.ContentDocumentId + '|' + l.LinkedEntityId);
        }
        for (Id t : targets) {
            for (Id d : docIds) {
                if (existing.contains(d + '|' + t)) continue;
                out.add(new ContentDocumentLink(ContentDocumentId = d, LinkedEntityId = t, ShareType = 'I', Visibility = 'AllUsers'));
            }
        }
        return out;
    }

    private static void setIfBlank(SObject rec, String field, Object value) {
        if (value == null) return;
        if (value instanceof String && String.isBlank((String) value)) return;
        Object cur = rec.get(field);
        if (cur == null || (cur instanceof String && String.isBlank((String) cur))) rec.put(field, value);
    }

    private static String joinNonBlank(String a, String b) {
        if (String.isBlank(a)) return b;
        if (String.isBlank(b) || a.equalsIgnoreCase(b)) return a;
        return a + '; ' + b;
    }

    private static String left(String s, Integer n) {
        return s == null ? null : s.left(n);
    }

    private static Id rtId(Schema.SObjectType t, String devName) {
        Schema.RecordTypeInfo i = t.getDescribe().getRecordTypeInfosByDeveloperName().get(devName);
        return i == null ? null : i.getRecordTypeId();
    }

    private static Set<String> picklistValues(Schema.SObjectField f) {
        Set<String> out = new Set<String>();
        for (Schema.PicklistEntry e : f.getDescribe().getPicklistValues()) {
            if (e.isActive()) out.add(e.getValue());
        }
        return out;
    }

    private static Boolean isPlaceholderCompany(String raw) {
        if (String.isBlank(raw)) return true;
        String t = raw.trim().toLowerCase();
        return t == TEMP_ACCOUNT.toLowerCase()
            || t == 'unknown' || t == 'not specified' || t == 'not mentioned'
            || t == 'n/a' || t == 'na' || t == 'none' || t == 'null'
            || t == 'client' || t == 'company' || t == 'tbd'
            || t == 'undisclosed' || t == 'confidential';
    }

    private static String matchPicklist(String v, Set<String> allowed) {
        if (v == null) return null;
        for (String a : allowed) {
            if (a.equalsIgnoreCase(v.trim())) return a;
        }
        return null;
    }
}
