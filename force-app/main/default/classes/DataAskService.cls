/**
 * Magic Search v3 (27-11-2026): answer plain-English questions about any standard or custom object,
 * e.g. "how many opportunities were created last week?" -> the list of those Opportunities and the count.
 *
 * 1. Object finder: matches the question's words to object names (all custom objects + common standard ones),
 *    plus recruiter words (clients, jobs, JDs, candidates, interviews, leaves ...).
 * 2. Schema hints: the fields the user can read on the top 3 objects (with picklist values, record types).
 * 3. Einstein (Qbay_Ask_Data prompt) writes one SOQL query from those hints only.
 * 4. Safety: SELECT only, one main object the user can read, no semicolons, LIMIT 200 enforced,
 *    run in USER MODE (the user's own sharing and field access), so nobody sees more than they already could.
 * 5. The count is computed with a COUNT() query of the same filter.
 *
 * 09-12-2026 (fixes 1, 2, 3, 13): MagicSearchRules answers record type / picklist / open-closed / owner / date / city
 * questions on any object without Einstein ("show me the Direct Customers records", "opportunities in Qualified stage",
 * "open cases", "leads with status Working"). Only questions the rules cannot fully read still go to Einstein.
 * Every answer says how it was understood, and offers the matching list view.
 */
public with sharing class DataAskService {

    public static final String TEMPLATE = 'Qbay_Ask_Data';
    public static final Integer MAX_ROWS = 200;
    @TestVisible private static String mockResponse;

    private static final List<String> STANDARD_OBJECTS = new List<String>{
        'Account', 'Contact', 'Opportunity', 'Lead', 'Case', 'Task', 'Event', 'User', 'Campaign', 'Contract', 'Product2', 'ContentDocument'
    };
    /** Recruiter words -> object. */
    private static final Map<String, String> SYNONYMS = new Map<String, String>{
        'client' => 'Account', 'customer' => 'Account', 'company' => 'Account', 'candidate' => 'Account',
        'employee' => 'Account', 'contractor' => 'Account', 'account' => 'Account',
        'deal' => 'Opportunity', 'requirement' => 'Opportunity', 'opening' => 'Opportunity', 'position' => 'Opportunity',
        'vacancy' => 'Opportunity', 'job' => 'Opportunity', 'opportunity' => 'Opportunity', 'oppty' => 'Opportunity',
        'jd' => 'Job_Description__c', 'description' => 'Job_Description__c',
        'interview' => 'Interview__c', 'match' => 'Job_Match__c', 'shortlist' => 'Presented_Candidate__c',
        'presented' => 'Presented_Candidate__c', 'submission' => 'Presented_Candidate__c',
        'skill' => 'Employee_Skill__c', 'certification' => 'Certification__c', 'certificate' => 'Certification__c',
        'project' => 'Project_Experience__c', 'intake' => 'Service__c', 'upload' => 'Service__c',
        'leave' => 'Leave_Request__c', 'holiday' => 'Holiday__c', 'attendance' => 'Employee_Attendance__c',
        'offer' => 'Candidate__c', 'onboarding' => 'Candidate__c', 'user' => 'User', 'task' => 'Task', 'meeting' => 'Event',
        'lead' => 'Lead', 'case' => 'Case', 'file' => 'ContentDocument', 'document' => 'ContentDocument'
    };
    private static final Set<String> IGNORE_WORDS = new Set<String>{
        'how', 'many', 'much', 'what', 'which', 'who', 'show', 'list', 'give', 'get', 'me', 'all', 'the', 'a', 'an', 'of', 'in',
        'on', 'for', 'with', 'and', 'or', 'were', 'was', 'is', 'are', 'by', 'created', 'last', 'this', 'week', 'month', 'year',
        'today', 'yesterday', 'my', 'our', 'record', 'records', 'count', 'number', 'from', 'to', 'at', 'did', 'do', 'have', 'has'
    };

    public class Column {
        @AuraEnabled public String fieldName;
        @AuraEnabled public String label;
        @AuraEnabled public String type;
    }

    public class Answer {
        @AuraEnabled public String title;
        @AuraEnabled public String note;
        @AuraEnabled public String objectApiName;
        @AuraEnabled public String objectLabel;
        @AuraEnabled public Integer totalCount;
        @AuraEnabled public List<Column> columns = new List<Column>();
        @AuraEnabled public List<Map<String, Object>> rows = new List<Map<String, Object>>();
        @AuraEnabled public String soql;
        /** "Understood as: Accounts where record type is Direct Customers." */
        @AuraEnabled public String understood;
        @AuraEnabled public Boolean usedAi = false;
        /** 22-12-2026: true = Einstein is needed; nothing was searched, Magic Search asks the user first. */
        @AuraEnabled public Boolean needsAiConfirm = false;
        @AuraEnabled public String confirmReason;
        /** Fix 13: list view to open the same kind of records in the standard list (filters, inline edit, Chatter). */
        @AuraEnabled public String listViewApiName;
        @AuraEnabled public String listViewLabel;
        /** True when the list view has the same filter (its name matches); false = the object's "All" view. */
        @AuraEnabled public Boolean listViewExact = false;
        /** 16-12-2026: 'setup' when read from the org setup (OrgSetupService), otherwise empty. */
        @AuraEnabled public String source;
        /** 17-12-2026: the kind of setup question (FIELDS, RECORD_TYPES ...), used for the recommended next questions. */
        @AuraEnabled public String setupTopic;
        /** 17-12-2026: the record type the rules read, to open the right Candidate Matching tab. */
        @AuraEnabled public String recordTypeDeveloperName;
    }

    /** Fix 3: what the search box will do, shown to the user before any people / data search runs. */
    /**
     * 16-12-2026: greetings and small talk ("hello hi how are you", often from voice search). A question made only of
     * these words is not searched: Magic Search answers with a short help text instead (RoutePlan.kind = 'chat').
     */
    @TestVisible
    private static final Set<String> CHAT_WORDS = new Set<String>{
        'hello', 'hi', 'hii', 'hiii', 'hey', 'hai', 'helo', 'hallo', 'hiya', 'yo', 'greetings', 'namaste', 'vanakkam',
        'good', 'morning', 'afternoon', 'evening', 'night', 'day', 'how', 'are', 'is', 'am', 'you', 'u', 'r', 'ya', 'doing',
        'it', 'going', 'what', 'whats', 's', 'up', 'sup', 'wassup', 'thanks', 'thank', 'thx', 'ok', 'okay', 'k', 'fine',
        'great', 'nice', 'cool', 'bye', 'goodbye', 'see', 'later', 'test', 'testing', 'yes', 'no', 'please', 'there', 'can',
        'could', 'do', 'help', 'me', 'your', 'name', 'who', 'i', 'im', 'and', 'so', 'much', 'very', 'the', 'a', 'to',
        'magic', 'search', 'assistant', 'bot', 'qbay', 'dear', 'sir', 'madam', 'friend', 'all', 'everyone'
    };

    /** True when the question has words, and every one of them is a greeting / small-talk word. */
    @TestVisible
    private static Boolean isSmallTalk(String question) {
        if (String.isBlank(question)) return false;
        Integer words = 0;
        for (String w : question.toLowerCase().split('[^a-z0-9]+')) {
            if (String.isBlank(w)) continue;
            if (!CHAT_WORDS.contains(w) && !MagicSearchChat.WORDS.contains(w)) return false;
            words++;
        }
        return words > 0;
    }

    /** Job titles, people words and experience: the question is about people even when no skill is recognised. */
    private static final Pattern PEOPLE_QUESTION = Pattern.compile(
        '(?i)\\b(candidates?|employees?|contractors?|people|persons?|resumes?|cvs?|profiles?|freshers?|developers?|engineers?|'
        + 'consultants?|architects?|analysts?|testers?|administrators?|admins?|designers?|managers?|leads?|specialists?|'
        + 'programmers?|experts?|interns?|trainees?|skills?|skilled|certified|certifications?|experience|experienced|knows?|'
        + 'who (has|have|knows|can))\\b');

    /**
     * 16-12-2026: rules only, no AI. A question with no record words is a people search only when it looks like one:
     * people words or job titles, an experience phrase, or a word that is a skill name in the org.
     */
    @TestVisible
    private static Boolean looksLikePeopleSearch(String question) {
        if (PEOPLE_QUESTION.matcher(question).find()) return true;
        CandidateSearchController.Parsed p = CandidateSearchController.parse(question);
        if (p.minYears != null) return true;
        if (p.keywords.isEmpty()) return false;
        return ![SELECT Id FROM Employee_Skill__c WHERE Name IN :p.keywords WITH USER_MODE LIMIT 1].isEmpty()
            || ![SELECT Id FROM Certification__c WHERE Name IN :p.keywords WITH USER_MODE LIMIT 1].isEmpty();
    }

    public class RoutePlan {
        /** people | data | chat (16-12-2026: greeting / small talk, nothing is searched) */
        @AuraEnabled public String kind;
        @AuraEnabled public String understood;
        /** People search: the Account record types to search in (Candidates, Employee, Contractor), when the question names one. */
        @AuraEnabled public List<String> recordTypes = new List<String>();
        /** 17-12-2026: true = Magic Search shows what it understood and waits for "Yes, search" before searching. */
        @AuraEnabled public Boolean confirm = false;
        /** 17-12-2026: kind 'action' - create, edit or delete a record (MagicSearchActions). */
        @AuraEnabled public MagicSearchActions.ActionPlan action;
        /** 17-12-2026: why it asks, shown with the confirmation. */
        @AuraEnabled public String confirmReason;
        /** 17-12-2026: people search - the words that will be searched, and the minimum years. */
        @AuraEnabled public List<String> keywords = new List<String>();
        @AuraEnabled public Decimal minYears;
        /** 22-12-2026: the rules cannot answer this alone, so Einstein would write the search (confirmed first). */
        @AuraEnabled public Boolean usesAi = false;
    }

    private static final String AI_CONFIRM_REASON = 'The rules could not read this question fully, so Einstein will write the search (1 AI call).';

    // =====================================================================
    // Entry point
    // =====================================================================

    @AuraEnabled
    public static Answer ask(String question) {
        return askChecked(question, true);
    }

    /**
     * 22-12-2026 (CM-MSR-008): Einstein is called only when aiAllowed is true, i.e. after the user
     * clicked "Yes, search" on the confirmation. Otherwise a question the rules cannot fully answer
     * comes back with needsAiConfirm = true and nothing is sent to Einstein.
     */
    @AuraEnabled
    public static Answer askChecked(String question, Boolean aiAllowed) {
        if (String.isBlank(question)) throw error('Please type a question.');
        if (question.length() > 500) throw error('Please keep the question under 500 characters.');
        // 16-12-2026: questions about the org setup (objects, fields, picklists, record types, users, flows ...)
        OrgSetupService.Topic setup = OrgSetupService.detect(question);
        if (setup != null) return OrgSetupService.answer(setup);
        List<String> objects = pickObjects(question);
        // fixes 1, 2: rules first - no AI call when the question is fully understood
        MagicSearchRules.Plan rules = MagicSearchRules.parse(question, objects);
        if (rules != null && rules.complete()) return answerFromRules(rules);
        if (objects.isEmpty()) {
            throw error('I could not tell which records you mean. Try naming them, for example "opportunities", "clients", "interviews" or "job descriptions".');
        }
        if (aiAllowed != true) {
            Answer c = new Answer();
            c.needsAiConfirm = true;
            c.understood = rules != null && rules.objectApiName != null && !String.isBlank(rules.understoodText())
                ? rules.understoodText()
                : 'Asking Einstein about ' + Schema.getGlobalDescribe().get(objects[0].toLowerCase()).getDescribe(SObjectDescribeOptions.DEFERRED).getLabelPlural() + '.';
            c.confirmReason = AI_CONFIRM_REASON;
            return c;
        }
        String schemaText = describeForPrompt(objects);
        String raw;
        try {
            raw = callPrompt(question, schemaText);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'DataAskService', 'callPrompt');
            throw error('The AI service is not available right now. Please try again in a minute.');
        }
        Map<String, Object> parsed = AiJson.parse(raw);
        String soql = parsed == null ? null : AiJson.str(parsed, 'soql');
        if (soql == null) throw error('The AI could not turn this question into a search. Try rephrasing it with the record name and a date or status.');

        Answer a = new Answer();
        a.usedAi = true;
        a.title = AiJson.str(parsed, 'title');
        a.note = AiJson.str(parsed, 'note');
        String safe = makeSafe(soql);
        a.soql = safe;
        a.objectApiName = mainObject(safe);
        Schema.DescribeSObjectResult d = Schema.getGlobalDescribe().get(a.objectApiName).getDescribe(SObjectDescribeOptions.DEFERRED);
        a.objectLabel = d.getLabelPlural();
        if (String.isBlank(a.title)) a.title = a.objectLabel;

        List<SObject> records;
        try {
            records = Database.query(safe, AccessLevel.USER_MODE);
            a.totalCount = Database.countQuery(countQueryOf(safe), AccessLevel.USER_MODE);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'DataAskService', 'run: ' + safe.left(200));
            throw error('The search could not run: ' + e.getMessage().left(200) + ' Try rephrasing the question.');
        }
        fillTable(a, records, d);
        a.understood = 'Understood by Einstein' + (String.isBlank(a.note) ? '.' : ': ' + a.note);
        addListView(a, rules != null && rules.objectApiName == a.objectApiName ? rules : null);
        return a;
    }
    /** Fixes 1, 2: the rules understood the whole question; run it in user mode, no AI. */
    @TestVisible
    private static Answer answerFromRules(MagicSearchRules.Plan plan) {
        Answer a = new Answer();
        String q = MagicSearchRules.soql(plan, MAX_ROWS);
        a.soql = q;
        a.objectApiName = plan.objectApiName;
        Schema.DescribeSObjectResult d = Schema.getGlobalDescribe().get(a.objectApiName.toLowerCase()).getDescribe(SObjectDescribeOptions.DEFERRED);
        a.objectLabel = d.getLabelPlural();
        a.title = (plan.recordTypeLabel != null ? plan.recordTypeLabel + ' ' : '') + a.objectLabel;
        a.understood = plan.understoodText();
        a.note = a.understood;
        List<SObject> records;
        try {
            records = Database.query(q, AccessLevel.USER_MODE);
            a.totalCount = Database.countQuery(countQueryOf(q), AccessLevel.USER_MODE);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'DataAskService', 'rules: ' + q.left(200));
            throw error('The search could not run: ' + e.getMessage().left(200));
        }
        fillTable(a, records, d);
        addListView(a, plan);
        return a;
    }

    private static void addListView(Answer a, MagicSearchRules.Plan plan) {
        try {
            MagicSearchRules.Plan p = plan;
            if (p == null) {
                p = new MagicSearchRules.Plan();
                p.objectApiName = a.objectApiName;
            }
            ListView v = MagicSearchRules.listViewFor(p);
            if (v == null) return;
            a.recordTypeDeveloperName = p.recordTypeDeveloperName;
            a.listViewApiName = v.DeveloperName;
            a.listViewLabel = v.Name;
            a.listViewExact = p.listViewHint != null && v.Name.toLowerCase().contains(p.listViewHint.toLowerCase());
        } catch (Exception e) {
            // no list view is not an error
        }
    }

    private static final Pattern DATA_INTENT = Pattern.compile(
        '(?i)\\b(how many|count|number of|created|modified|closed|last|this|today|yesterday|since|between|week|month|year|status|stage|owner|list of|all)\\b');
    private static final Set<String> PEOPLE_OBJECTS = new Set<String>{ 'Account', 'Candidate__c', 'Employee_Skill__c', 'Certification__c', 'Project_Experience__c' };

    /**
     * "people" = find candidates by skills / experience (ranked people search);
     * "data"   = a question about records ("how many opportunities were created last week?").
     */
    @AuraEnabled
    public static String route(String question) {
        return plan(question).kind;
    }

    /**
     * Fixes 1, 3 (09-12-2026): decides people vs data with the rules, and says so.
     *  - a record type that is not people (Direct Customers, Channel Partners, Resourcing) = data;
     *  - Candidates / Employee / Contractor with skill words left = people search in that record type;
     *  - any other question the rules fully understand (status, stage, dates, open, my ...) = data;
     *  - otherwise the earlier rule (object words + date / count / status words).
     */
    @AuraEnabled
    public static RoutePlan plan(String question) {
        RoutePlan r = routeQuestion(question);
        try {
            addConfirmation(r, question);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'DataAskService', 'plan');
        }
        return r;
    }

    /**
     * 17-12-2026: ask before searching when a wrong guess is likely (rules only):
     *  - a people search with no skill or role named, or a long question (more than 12 words);
     *  - a records question the rules could not read, so Einstein would write the query (1 AI call).
     * Voice questions are always confirmed by the component itself.
     */
    @TestVisible
    private static void addConfirmation(RoutePlan r, String question) {
        if (String.isBlank(question)) return;
        Integer words = question.normalizeSpace().split(' ').size();
        if (r.kind == 'people') {
            CandidateSearchController.Parsed p = CandidateSearchController.parse(question);
            r.keywords = p.keywords;
            r.minYears = p.minYears;
            if (p.keywords.isEmpty()) {
                r.confirm = true;
                r.confirmReason = 'No skill or role was named, so this lists the strongest profiles.';
            } else if (words > 12) {
                r.confirm = true;
                r.confirmReason = 'This is a long question, so please check the words that will be searched.';
            }
        } else if (r.kind == 'data' && r.usesAi == true) {
            r.confirm = true;
            r.confirmReason = AI_CONFIRM_REASON;
        }
    }

    private static RoutePlan routeQuestion(String question) {
        RoutePlan r = new RoutePlan();
        r.kind = 'people';
        if (String.isBlank(question)) return r;
        if (isSmallTalk(question)) {
            r.kind = 'chat';
            r.understood = MagicSearchChat.reply(question); // 16-12-2026: a friendly reply to what was said
            return r;
        }
        try {
            // 17-12-2026: "create / edit / delete ..." opens the form or offers the records found (MagicSearchActions)
            MagicSearchActions.ActionPlan act = MagicSearchActions.detect(question);
            if (act != null) {
                r.kind = 'action';
                r.action = act;
                r.understood = act.message;
                return r;
            }
            // 16-12-2026: org setup questions are answered from the setup (no AI)
            OrgSetupService.Topic setup = OrgSetupService.detect(question);
            if (setup != null) {
                r.kind = 'data';
                r.understood = OrgSetupService.understoodText(setup);
                return r;
            }
            List<String> objects = pickObjects(question);
            MagicSearchRules.Plan p = MagicSearchRules.parse(question, objects);
            if (p != null) {
                if (p.isPeopleRecordType() && !p.leftover.isEmpty()) {
                    r.recordTypes.add(p.recordTypeDeveloperName);
                    // 17-12-2026: show the words that are really searched (request words like "present", "best" are not)
                    List<String> kws = CandidateSearchController.parse(question).keywords;
                    r.understood = kws.isEmpty()
                        ? 'Showing the strongest ' + p.recordTypeLabel + ' profiles.'
                        : 'Searching ' + p.recordTypeLabel + ' by skills and experience: ' + String.join(kws, ', ') + '.';
                    return r;
                }
                if (p.recordTypeLabel != null || p.complete()) {
                    r.kind = 'data';
                    r.understood = p.understoodText();
                    // 22-12-2026 (CM-MSR-008): ask() answers from the rules only when the plan is complete;
                    // a record type with other words left over goes to Einstein, so it must be confirmed
                    r.usesAi = !p.complete() && !objects.isEmpty();
                    return r;
                }
            }
            if (objects.isEmpty()) {
                // 16-12-2026 (rules only, no AI): no record words and nothing that looks like a people search = ask the user
                if (!looksLikePeopleSearch(question)) {
                    r.kind = 'unclear';
                    r.understood = 'I am not sure what you are looking for. Is it people (candidates, employees, contractors) or records?';
                }
                return r;
            }
            // the best-matching object decides: people objects without a date / count / status word = people search
            if (!PEOPLE_OBJECTS.contains(objects[0]) || DATA_INTENT.matcher(question).find()) {
                r.kind = 'data';
                r.usesAi = true;
                r.understood = 'Asking Einstein about ' + Schema.getGlobalDescribe().get(objects[0].toLowerCase()).getDescribe(SObjectDescribeOptions.DEFERRED).getLabelPlural() + '.';
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'DataAskService', 'plan');
        }
        return r;
    }

    // =====================================================================
    // 1. Object finder
    // =====================================================================

    public static List<String> pickObjects(String question) {
        Set<String> words = new Set<String>();
        for (String w : question.toLowerCase().split('[^a-z0-9]+')) {
            if (w.length() < 2 || IGNORE_WORDS.contains(w)) continue;
            words.add(singular(w));
        }
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        Map<String, Integer> score = new Map<String, Integer>();
        for (String w : words) {
            if (SYNONYMS.containsKey(w) && gd.containsKey(SYNONYMS.get(w).toLowerCase())) add(score, SYNONYMS.get(w), 3);
        }
        List<String> names = new List<String>(STANDARD_OBJECTS);
        for (String key : gd.keySet()) {
            if (key.endsWith('__c')) names.add(key);
        }
        for (String n : names) {
            List<String> tokens = nameTokens(n);
            if (tokens.isEmpty()) continue;
            Integer hits = 0;
            for (String t : tokens) if (words.contains(t)) hits++;
            if (hits == 0) continue;
            // all words of the object name present = strong match
            add(score, n, hits == tokens.size() ? 2 + hits : hits);
        }
        List<ScoredName> ranked = new List<ScoredName>();
        for (String n : score.keySet()) {
            Schema.SObjectType t = gd.get(n.toLowerCase());
            if (t == null) continue;
            Schema.DescribeSObjectResult d = t.getDescribe(SObjectDescribeOptions.DEFERRED);
            if (!d.isAccessible() || !d.isQueryable()) continue;
            ranked.add(new ScoredName(d.getName(), score.get(n)));
        }
        ranked.sort();
        List<String> out = new List<String>();
        for (Integer i = 0; i < ranked.size() && i < 3; i++) out.add(ranked[i].name);
        return out;
    }

    private class ScoredName implements Comparable {
        String name;
        Integer score;
        ScoredName(String name, Integer score) { this.name = name; this.score = score; }
        public Integer compareTo(Object o) {
            ScoredName b = (ScoredName) o;
            if (score != b.score) return score > b.score ? -1 : 1;
            return name.length() - b.name.length();
        }
    }

    private static void add(Map<String, Integer> m, String k, Integer v) {
        m.put(k, (m.containsKey(k) ? m.get(k) : 0) + v);
    }

    @TestVisible
    private static String singular(String w) {
        if (w.endsWith('ies') && w.length() > 4) return w.left(w.length() - 3) + 'y';
        if (w.endsWith('sses')) return w.left(w.length() - 2);
        if (w.endsWith('es') && (w.endsWith('ches') || w.endsWith('shes') || w.endsWith('xes'))) return w.left(w.length() - 2);
        if (w.endsWith('s') && !w.endsWith('ss') && w.length() > 2) return w.left(w.length() - 1);
        return w;
    }

    /** "Job_Description__c" -> [job, description]; "Product2" -> [product]. */
    private static List<String> nameTokens(String apiName) {
        String s = apiName.removeEnd('__c').replaceAll('([a-z])([A-Z])', '$1_$2').toLowerCase().replaceAll('[0-9]', '');
        List<String> out = new List<String>();
        for (String t : s.split('_+')) if (t.length() >= 2) out.add(t);
        return out;
    }

    // =====================================================================
    // 2. Schema hints for the prompt
    // =====================================================================

    @TestVisible
    private static String describeForPrompt(List<String> objects) {
        List<String> lines = new List<String>{
            'Today: ' + Date.today().format() + ' (' + String.valueOf(Date.today()) + '). User: ' + UserInfo.getName() + '.'
        };
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        for (String o : objects) {
            Schema.DescribeSObjectResult d = gd.get(o.toLowerCase()).getDescribe();
            lines.add('');
            lines.add('Object ' + d.getName() + ' (' + d.getLabel() + ' / ' + d.getLabelPlural() + ')');
            List<String> rts = new List<String>();
            for (Schema.RecordTypeInfo rt : d.getRecordTypeInfos()) {
                if (rt.isActive() && !rt.isMaster()) rts.add(rt.getDeveloperName());
            }
            if (!rts.isEmpty()) lines.add('  Record types (RecordType.DeveloperName): ' + String.join(rts, ', '));
            Integer n = 0;
            for (Schema.SObjectField f : d.fields.getMap().values()) {
                Schema.DescribeFieldResult fd = f.getDescribe();
                if (!fd.isAccessible() || n >= 70) continue;
                String t = String.valueOf(fd.getType()).toLowerCase();
                if (t == 'address' || t == 'location' || t == 'base64' || t == 'encryptedstring') continue;
                String line = '  ' + fd.getName() + ' (' + fd.getLabel() + ', ' + t;
                if (t == 'reference' && fd.getRelationshipName() != null && !fd.getReferenceTo().isEmpty()) {
                    line += ' -> ' + fd.getReferenceTo()[0] + ', use ' + fd.getRelationshipName() + '.Name';
                }
                if (t == 'picklist' || t == 'multipicklist') {
                    List<String> vals = new List<String>();
                    for (Schema.PicklistEntry pe : fd.getPicklistValues()) {
                        if (pe.isActive() && vals.size() < 15) vals.add(pe.getValue());
                    }
                    if (!vals.isEmpty()) line += ': ' + String.join(vals, ' | ');
                }
                lines.add(line + ')');
                n++;
            }
        }
        return String.join(lines, '\n').left(30000);
    }

    // =====================================================================
    // 3. Prompt call
    // =====================================================================

    @TestVisible
    private static String callPrompt(String question, String schemaText) {
        // P12 (07-12-2026, switch retired 08-12-2026): the AI call goes through the shared AiService
        AiService.Request r = new AiService.Request(TEMPLATE).input('Input:question', question).input('Input:schema', schemaText);
        r.emptyMessage = 'The AI returned an empty answer.';
        r.mock = mockResponse;
        r.source = 'DataAskService';
        return AiService.call(r);
    }

    // =====================================================================
    // 4. Safety
    // =====================================================================

    @TestVisible
    private static String makeSafe(String soql) {
        String s = soql.replaceAll('(?i)```(sql)?|`', '').replaceAll('\\s+', ' ').trim().removeEnd(';').trim();
        String u = s.toUpperCase();
        if (!u.startsWith('SELECT ')) throw error('The AI answer was not a search. Try rephrasing the question.');
        if (s.contains(';')) throw error('The AI answer was not a single search. Try rephrasing the question.');
        if (u.countMatches(' FROM ') != 1 || u.contains('(SELECT')) throw error('That question needs a combined search across objects. Ask about one kind of record at a time.');
        if (Pattern.compile('(?i)\\b(FOR UPDATE|FOR VIEW|FOR REFERENCE|UPDATE TRACKING|UPDATE VIEWSTAT|ALL ROWS|TYPEOF)\\b').matcher(s).find()) {
            throw error('That kind of search is not allowed here.');
        }
        String obj = mainObject(s);
        Schema.SObjectType t = Schema.getGlobalDescribe().get(obj.toLowerCase());
        if (t == null || !t.getDescribe(SObjectDescribeOptions.DEFERRED).isAccessible()) throw error('You do not have access to ' + obj + '.');
        // one cap for every answer
        s = s.replaceAll('(?i)\\s+OFFSET\\s+\\d+', '').replaceAll('(?i)\\s+LIMIT\\s+\\d+', '');
        return s + ' LIMIT ' + MAX_ROWS;
    }

    @TestVisible
    private static String mainObject(String soql) {
        Matcher m = Pattern.compile('(?i)\\sFROM\\s+([A-Za-z0-9_]+)').matcher(soql);
        if (!m.find()) throw error('The AI answer did not name an object.');
        return m.group(1);
    }

    @TestVisible
    private static String countQueryOf(String safe) {
        Integer fromPos = safe.toUpperCase().indexOf(' FROM ');
        String rest = safe.substring(fromPos);
        rest = rest.replaceAll('(?i)\\s+ORDER BY\\s.*$', '').replaceAll('(?i)\\s+LIMIT\\s+\\d+.*$', '');
        return 'SELECT COUNT()' + rest;
    }

    // =====================================================================
    // 5. Result table
    // =====================================================================

    private static void fillTable(Answer a, List<SObject> records, Schema.DescribeSObjectResult d) {
        List<String> fieldOrder = selectedFields(a.soql);
        Map<String, Schema.SObjectField> fmap = d.fields.getMap();
        String nameField = null;
        for (Schema.SObjectField f : fmap.values()) {
            if (f.getDescribe().isNameField()) { nameField = f.getDescribe().getName(); break; }
        }
        for (String path : fieldOrder) {
            if (path.equalsIgnoreCase('Id')) continue;
            Column c = new Column();
            c.fieldName = path.replace('.', '_');
            c.label = labelOf(path, fmap);
            c.type = path.contains('.') ? 'text' : typeOf(fmap.get(path.toLowerCase()));
            if (nameField != null && path.equalsIgnoreCase(nameField)) c.type = 'name';
            a.columns.add(c);
        }
        for (SObject r : records) {
            Map<String, Object> row = new Map<String, Object>{ 'Id' => r.Id, 'recordUrl' => '/' + r.Id };
            for (String path : fieldOrder) {
                if (path.equalsIgnoreCase('Id')) continue;
                row.put(path.replace('.', '_'), valueOf(r, path));
            }
            a.rows.add(row);
        }
    }

    private static List<String> selectedFields(String soql) {
        Integer fromPos = soql.toUpperCase().indexOf(' FROM ');
        List<String> out = new List<String>();
        for (String p : soql.substring(7, fromPos).split(',')) {
            String f = p.trim();
            if (f != '' && !out.contains(f)) out.add(f);
        }
        return out;
    }

    private static Object valueOf(SObject r, String path) {
        try {
            SObject cur = r;
            List<String> parts = path.split('\\.');
            for (Integer i = 0; i < parts.size() - 1; i++) {
                cur = cur.getSObject(parts[i]);
                if (cur == null) return null;
            }
            return cur.get(parts[parts.size() - 1]);
        } catch (Exception e) {
            return null;
        }
    }

    private static String labelOf(String path, Map<String, Schema.SObjectField> fmap) {
        if (path.contains('.')) {
            List<String> parts = path.split('\\.');
            return parts[0].replace('__r', '').replace('_', ' ') + ' ' + parts[parts.size() - 1].replace('__c', '').replace('_', ' ');
        }
        Schema.SObjectField f = fmap.get(path.toLowerCase());
        return f == null ? path : f.getDescribe().getLabel();
    }

    private static String typeOf(Schema.SObjectField f) {
        if (f == null) return 'text';
        Schema.DisplayType t = f.getDescribe().getType();
        if (t == Schema.DisplayType.DATE) return 'date';
        if (t == Schema.DisplayType.DATETIME) return 'datetime';
        if (t == Schema.DisplayType.CURRENCY) return 'currency';
        if (t == Schema.DisplayType.DOUBLE || t == Schema.DisplayType.INTEGER || t == Schema.DisplayType.PERCENT) return 'number';
        if (t == Schema.DisplayType.BOOLEAN) return 'boolean';
        return 'text';
    }

    private static AuraHandledException error(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}