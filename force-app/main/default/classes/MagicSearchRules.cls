/**
 * Magic Search without AI (fixes 1, 2, 13 - 09-12-2026).
 *
 * Reads a plain-English question with rules and the org's own metadata, no Einstein call:
 *   - record types of the object, by label ("Direct Customers", "Channel Partners", "Resourcing");
 *   - picklist values ("Qualified" stage, "Working" status, "Closed Won"), longest phrase first;
 *   - open / closed / won / lost / converted, "my" = owned by me;
 *   - dates: today, yesterday, this / last week, month, quarter, year, last N days
 *     (created by default; "modified/updated", "closing/close date", "due" pick the other date fields);
 *   - "in Chennai" on the object's city / location fields.
 * Words that none of these explain are kept as leftovers. A plan with filters and no leftovers is complete,
 * so DataAskService answers it straight away (no AI). Otherwise the question goes to Einstein as before.
 *
 * All values are read from the describe of the object and escaped; the query runs in USER_MODE.
 */
public with sharing class MagicSearchRules {

    /** Account record types that are people: a question about them with skill words is a people search. */
    public static final Set<String> PEOPLE_RECORD_TYPES = new Set<String>{ 'Candidates', 'Employee', 'Contractor' };
    static final List<String> RECORD_TYPE_OBJECTS = new List<String>{ 'Account', 'Opportunity', 'Lead', 'Contact', 'Case' };
    /** Picklist fields tried first (a value like "New" may exist in many fields). */
    static final List<String> PRIORITY_FIELDS = new List<String>{ 'StageName', 'Status', 'Status__c', 'Stage__c', 'Type', 'Priority', 'Rating', 'Industry', 'LeadSource' };
    /** Picklist values too common to mean a filter on their own. */
    static final Set<String> GENERIC_VALUES = new Set<String>{
        'new', 'other', 'others', 'none', 'yes', 'no', 'all', 'open', 'closed', 'active', 'inactive', 'true', 'false', 'na', 'n a', 'high', 'low', 'medium'
    };
    /** Words that carry no filter (question words, object words are added per question). */
    static final Set<String> FILLER = new Set<String>{
        'how', 'many', 'much', 'what', 'which', 'who', 'show', 'list', 'give', 'get', 'find', 'me', 'all', 'the', 'a', 'an', 'of',
        'in', 'on', 'for', 'with', 'and', 'or', 'were', 'was', 'is', 'are', 'be', 'by', 'from', 'to', 'at', 'did', 'do', 'does',
        'have', 'has', 'that', 'there', 'their', 'record', 'type', 'types', 'recordtype', 'count', 'number', 'please', 'any',
        'status', 'stage', 'whose', 'where', 'it', 'them', 'those', 'these', 'this', 'last', 'created', 'added', 'new',
        'modified', 'updated', 'changed', 'closing', 'close', 'due', 'date', 'our', 'i', 'can', 'you', 'see', 'view', 'want',
        'need', 'only', 'currently', 'now', 'set', 'as', 'under', 'total', 'tell', 'about', 'entries', 'entry', 'data',
        // 22-12-2026 (CM-MSR-008): "How many open Resourcing jobs do we have?" left "we" unread and went to Einstein
        'we', 'us', 'they', 'he', 'she', 'got', 'been', 'having', 'will', 'would', 'could', 'should', 'kindly'
    };

    public class Plan {
        public String objectApiName;
        public List<String> conditions = new List<String>();
        public List<String> understood = new List<String>();
        public List<String> extraFields = new List<String>();
        public String recordTypeLabel;
        public String recordTypeDeveloperName;
        /** First matched picklist value or record type, used to find a matching list view. */
        public String listViewHint;
        public List<String> leftover = new List<String>();

        public Boolean hasFilters() { return !conditions.isEmpty(); }
        public Boolean complete() { return hasFilters() && leftover.isEmpty(); }
        public Boolean isPeopleRecordType() {
            return objectApiName == 'Account' && recordTypeDeveloperName != null && PEOPLE_RECORD_TYPES.contains(recordTypeDeveloperName);
        }
        public String understoodText() {
            if (objectApiName == null) return '';
            String label = Schema.getGlobalDescribe().get(objectApiName.toLowerCase()).getDescribe(SObjectDescribeOptions.DEFERRED).getLabelPlural();
            return 'Understood as: ' + label + (understood.isEmpty() ? '' : ' where ' + String.join(understood, ' and ')) + '.';
        }
    }

    // =====================================================================
    // Parse
    // =====================================================================

    /** pickedObjects = DataAskService's object guess (best first); may be empty. Returns null when no object is known. */
    public static Plan parse(String question, List<String> pickedObjects) {
        if (String.isBlank(question)) return null;
        List<String> words = words(question);
        Boolean[] used = new Boolean[words.size()];
        for (Integer i = 0; i < used.size(); i++) used[i] = false;
        Plan p = new Plan();

        // 0. a multi-word object name ("presented candidates") is the object, not the "Candidates" record type (09-12-2026)
        if (pickedObjects != null && !pickedObjects.isEmpty()) {
            Schema.SObjectType top = Schema.getGlobalDescribe().get(pickedObjects[0].toLowerCase());
            if (top != null) {
                for (String label : new List<String>{ top.getDescribe(SObjectDescribeOptions.DEFERRED).getLabelPlural(), top.getDescribe(SObjectDescribeOptions.DEFERRED).getLabel() }) {
                    List<String> lw = words(label);
                    if (lw.size() < 2) continue;
                    Integer at = find(words, used, lw);
                    if (at >= 0) { mark(used, at, lw.size()); break; }
                }
            }
        }

        // 1. record type (fix 1): the picked objects first, then the common ones
        List<String> rtObjects = new List<String>();
        if (pickedObjects != null) rtObjects.addAll(pickedObjects);
        for (String o : RECORD_TYPE_OBJECTS) if (!rtObjects.contains(o)) rtObjects.add(o);
        Boolean saysRecordType = question.toLowerCase().contains('record type') || question.toLowerCase().contains('recordtype');
        Integer bestLen = 0;
        String bestObj, bestLabel, bestDev;
        Integer[] bestAt;
        for (String o : rtObjects) {
            Schema.SObjectType t = Schema.getGlobalDescribe().get(o.toLowerCase());
            if (t == null) continue;
            Schema.DescribeSObjectResult d = t.getDescribe();
            if (!d.isAccessible() || !d.fields.getMap().containsKey('recordtypeid')) continue;
            Boolean picked = pickedObjects != null && pickedObjects.contains(d.getName());
            for (Schema.RecordTypeInfo rti : d.getRecordTypeInfos()) {
                if (rti.isMaster() || !rti.isActive()) continue;
                for (String phrase : new List<String>{ rti.getName(), rti.getName().split('\\s+[-\u2013\u2014]\\s+')[0], rti.getDeveloperName() }) {
                    List<String> pw = words(phrase);
                    if (pw.isEmpty()) continue;
                    // a one-word record type on an object the question does not name ("project") needs the words "record type"
                    if (pw.size() == 1 && !picked && !saysRecordType) continue;
                    Integer at = find(words, used, pw);
                    if (at >= 0 && pw.size() > bestLen) {
                        bestLen = pw.size();
                        bestObj = d.getName();
                        bestLabel = rti.getName();
                        bestDev = rti.getDeveloperName();
                        bestAt = new Integer[]{ at, pw.size() };
                    }
                }
            }
        }
        if (bestObj != null) {
            p.objectApiName = bestObj;
            p.recordTypeLabel = bestLabel;
            p.recordTypeDeveloperName = bestDev;
            p.listViewHint = bestLabel;
            p.conditions.add('RecordType.DeveloperName = \'' + String.escapeSingleQuotes(bestDev) + '\'');
            p.understood.add('record type is ' + bestLabel);
            p.extraFields.add('RecordType.Name');
            mark(used, bestAt[0], bestAt[1]);
        } else if (pickedObjects != null && !pickedObjects.isEmpty()) {
            p.objectApiName = pickedObjects[0];
        } else {
            return null;
        }

        Schema.DescribeSObjectResult d = Schema.getGlobalDescribe().get(p.objectApiName.toLowerCase()).getDescribe();
        Map<String, Schema.SObjectField> fmap = d.fields.getMap();
        markObjectWords(words, used, d);

        // 1b. "without email, phone or LinkedIn" = those fields are blank (09-12-2026, before picklists so field words stay fields)
        missing(p, words, used, fmap);

        // 2. picklist values (fix 2), longest phrase first, one value per field
        pickValues(p, words, used, d, fmap);

        // 3. open / closed / won / lost / converted / my
        flags(p, words, used, fmap);

        // 4. dates
        dates(p, words, used, fmap);

        // 5. "in Chennai"
        city(p, words, used, fmap);

        for (Integer i = 0; i < words.size(); i++) {
            if (used[i] || FILLER.contains(words[i]) || words[i].length() < 2 || words[i].isNumeric()) continue;
            p.leftover.add(words[i]);
        }
        return p;
    }

    // =====================================================================
    // Query
    // =====================================================================

    /** SELECT for the plan: the name, record type, filtered fields and a few useful standard fields the user can read. */
    public static String soql(Plan p, Integer maxRows) {
        Schema.DescribeSObjectResult d = Schema.getGlobalDescribe().get(p.objectApiName.toLowerCase()).getDescribe();
        Map<String, Schema.SObjectField> fmap = d.fields.getMap();
        List<String> fields = new List<String>{ 'Id' };
        String nameField = null;
        for (Schema.SObjectField f : fmap.values()) {
            Schema.DescribeFieldResult fd = f.getDescribe();
            if (fd.isNameField()) { nameField = fd.getName(); break; }
        }
        if (nameField != null) fields.add(nameField);
        List<String> wanted = new List<String>(p.extraFields);
        Map<String, List<String>> usual = new Map<String, List<String>>{
            'Opportunity' => new List<String>{ 'Account.Name', 'StageName', 'CloseDate', 'Amount' },
            'Lead' => new List<String>{ 'Company', 'Status', 'Email' },
            'Case' => new List<String>{ 'CaseNumber', 'Subject', 'Status', 'Priority' },
            'Contact' => new List<String>{ 'Account.Name', 'Email', 'Phone' },
            'Account' => new List<String>{ 'Phone', 'Industry' }
        };
        if (usual.containsKey(d.getName())) wanted.addAll(usual.get(d.getName()));
        wanted.add('Owner.Name');
        wanted.add('CreatedDate');
        for (String f : wanted) {
            if (fields.size() >= 8) break;
            if (fields.contains(f) || !readable(f, fmap)) continue;
            fields.add(f);
        }
        String q = 'SELECT ' + String.join(fields, ', ') + ' FROM ' + d.getName();
        if (!p.conditions.isEmpty()) q += ' WHERE ' + String.join(p.conditions, ' AND ');
        q += ' ORDER BY CreatedDate DESC LIMIT ' + maxRows;
        return q;
    }

    /** A list view of the object whose name contains the record type / value, else its "All" view. Null when none. */
    public static ListView listViewFor(Plan p) {
        List<ListView> views = [
            SELECT Id, Name, DeveloperName FROM ListView WHERE SobjectType = :p.objectApiName ORDER BY Name LIMIT 200
        ];
        if (views.isEmpty()) return null;
        if (p.listViewHint != null) {
            String hintText = p.listViewHint.toLowerCase();
            for (ListView v : views) if (v.Name.toLowerCase().contains(hintText)) return v;
        }
        for (ListView v : views) if (v.DeveloperName.startsWithIgnoreCase('All')) return v;
        return null;
    }

    // =====================================================================
    // Parts
    // =====================================================================

    static void pickValues(Plan p, List<String> words, Boolean[] used, Schema.DescribeSObjectResult d, Map<String, Schema.SObjectField> fmap) {
        List<Schema.DescribeFieldResult> fields = new List<Schema.DescribeFieldResult>();
        for (String name : PRIORITY_FIELDS) {
            Schema.SObjectField f = fmap.get(name.toLowerCase());
            if (f != null) fields.add(f.getDescribe());
        }
        for (Schema.SObjectField f : fmap.values()) {
            Schema.DescribeFieldResult fd = f.getDescribe();
            if (!PRIORITY_FIELDS.contains(fd.getName())) fields.add(fd);
        }
        // candidates: [length, field index, value]
        List<Object[]> found = new List<Object[]>();
        for (Integer fi = 0; fi < fields.size(); fi++) {
            Schema.DescribeFieldResult fd = fields[fi];
            if (fd.getType() != Schema.DisplayType.PICKLIST || !fd.isAccessible() || !fd.isFilterable()) continue;
            for (Schema.PicklistEntry e : fd.getPicklistValues()) {
                if (!e.isActive()) continue;
                List<String> pw = words(e.getLabel());
                if (pw.isEmpty() || GENERIC_VALUES.contains(String.join(pw, ' ')) || String.join(pw, ' ').length() < 3) continue;
                if (find(words, used, pw) >= 0) found.add(new Object[]{ pw.size(), fi, e });
            }
        }
        Set<String> doneFields = new Set<String>();
        for (Integer len = 6; len >= 1; len--) {
            for (Object[] c : found) {
                if ((Integer) c[0] != len) continue;
                Schema.DescribeFieldResult fd = fields[(Integer) c[1]];
                if (doneFields.contains(fd.getName())) continue;
                Schema.PicklistEntry e = (Schema.PicklistEntry) c[2];
                List<String> pw = words(e.getLabel());
                Integer at = find(words, used, pw);
                if (at < 0) continue;
                mark(used, at, pw.size());
                doneFields.add(fd.getName());
                p.conditions.add(fd.getName() + ' = \'' + String.escapeSingleQuotes(e.getValue()) + '\'');
                p.understood.add(fd.getLabel() + ' is ' + e.getLabel());
                p.extraFields.add(fd.getName());
                if (p.listViewHint == null) p.listViewHint = e.getLabel();
            }
        }
    }

    static void flags(Plan p, List<String> words, Boolean[] used, Map<String, Schema.SObjectField> fmap) {
        Boolean hasClosed = readable('IsClosed', fmap);
        for (Integer i = 0; i < words.size(); i++) {
            if (used[i]) continue;
            String w = words[i];
            Boolean negated = i > 0 && (words[i - 1] == 'not' || words[i - 1] == 'un');
            if ((w == 'open' || w == 'pending') && hasClosed) {
                p.conditions.add('IsClosed = false'); p.understood.add('open'); used[i] = true;
            } else if (w == 'closed' && hasClosed) {
                p.conditions.add('IsClosed = ' + (negated ? 'false' : 'true')); p.understood.add(negated ? 'open' : 'closed'); used[i] = true;
            } else if (w == 'won' && readable('IsWon', fmap)) {
                p.conditions.add('IsWon = true'); p.understood.add('won'); used[i] = true;
            } else if (w == 'lost' && readable('IsWon', fmap) && hasClosed) {
                p.conditions.add('IsClosed = true'); p.conditions.add('IsWon = false'); p.understood.add('lost'); used[i] = true;
            } else if ((w == 'converted' || w == 'unconverted') && readable('IsConverted', fmap)) {
                Boolean v = w == 'converted' && !negated;
                p.conditions.add('IsConverted = ' + v); p.understood.add(v ? 'converted' : 'not converted'); used[i] = true;
            } else if (w == 'my' || w == 'mine') {
                if (readable('OwnerId', fmap)) {
                    p.conditions.add('OwnerId = \'' + UserInfo.getUserId() + '\''); p.understood.add('owned by me');
                }
                used[i] = true;
            }
            if (used[i] && negated) used[i - 1] = true;
        }
    }

    static final Map<String, String> PERIODS = new Map<String, String>{
        'today' => 'TODAY', 'yesterday' => 'YESTERDAY', 'this week' => 'THIS_WEEK', 'last week' => 'LAST_WEEK',
        'this month' => 'THIS_MONTH', 'last month' => 'LAST_MONTH', 'this quarter' => 'THIS_QUARTER', 'last quarter' => 'LAST_QUARTER',
        'this year' => 'THIS_YEAR', 'last year' => 'LAST_YEAR', 'next week' => 'NEXT_WEEK', 'next month' => 'NEXT_MONTH'
    };

    static void dates(Plan p, List<String> words, Boolean[] used, Map<String, Schema.SObjectField> fmap) {
        String literal, said;
        Integer at = -1, len = 0;
        for (String k : PERIODS.keySet()) {
            List<String> pw = k.split(' ');
            Integer i = find(words, used, pw);
            if (i >= 0) { literal = PERIODS.get(k); said = k; at = i; len = pw.size(); break; }
        }
        if (literal == null) {
            // last 7 days / past 30 days
            for (Integer i = 0; i + 2 < words.size(); i++) {
                if (!used[i] && (words[i] == 'last' || words[i] == 'past') && words[i + 1].isNumeric() && words[i + 2].startsWith('day')) {
                    literal = 'LAST_N_DAYS:' + Integer.valueOf(words[i + 1]); said = 'last ' + words[i + 1] + ' days'; at = i; len = 3;
                    break;
                }
            }
        }
        if (literal == null) return;
        String text = ' ' + String.join(words, ' ') + ' ';
        String field = 'CreatedDate', what = 'created';
        if ((text.contains(' modified ') || text.contains(' updated ') || text.contains(' changed ')) && readable('LastModifiedDate', fmap)) {
            field = 'LastModifiedDate'; what = 'last modified';
        } else if ((text.contains(' closing ') || text.contains(' close ')) && readable('CloseDate', fmap)) {
            field = 'CloseDate'; what = 'close date';
        } else if (text.contains(' due ') && readable('ActivityDate', fmap)) {
            field = 'ActivityDate'; what = 'due';
        } else {
            // a date field named by the question: "interviews scheduled this month" -> Scheduled Date Time, "joining" -> Joining Date
            Set<String> skip = new Set<String>{ 'date', 'time', 'created', 'last', 'modified', 'system', 'stamp', 'the', 'of', 'on' };
            // the object's own name is not a hint ("interviews" must not pick "Interview Date" over "Scheduled")
            skip.addAll(words(Schema.getGlobalDescribe().get(p.objectApiName.toLowerCase()).getDescribe(SObjectDescribeOptions.DEFERRED).getLabel()));
            for (Schema.SObjectField f : fmap.values()) {
                Schema.DescribeFieldResult fd = f.getDescribe();
                if (fd.getType() != Schema.DisplayType.DATE && fd.getType() != Schema.DisplayType.DATETIME) continue;
                if (!fd.isCustom() || !fd.isAccessible() || !fd.isFilterable()) continue;
                Boolean hit = false;
                for (String lw : words(fd.getLabel())) {
                    if (lw.length() < 4 || skip.contains(lw)) continue;
                    for (Integer i = 0; i < words.size(); i++) {
                        String w = words[i];
                        if (w == lw || w == lw.removeEnd('e') + 'ing' || w == lw + 'ed' || w == lw + 'd') { hit = true; used[i] = true; }
                    }
                    if (hit) break;
                }
                if (hit) { field = fd.getName(); what = fd.getLabel(); break; }
            }
        }
        p.conditions.add(field + ' = ' + literal);
        p.understood.add(what + ' ' + said);
        if (field != 'CreatedDate') p.extraFields.add(field);
        mark(used, at, len);
    }

    static void city(Plan p, List<String> words, Boolean[] used, Map<String, Schema.SObjectField> fmap) {
        List<String> cityFields = new List<String>();
        for (Schema.SObjectField f : fmap.values()) {
            Schema.DescribeFieldResult fd = f.getDescribe();
            String n = fd.getName().toLowerCase();
            if (!(n.contains('city') || n.contains('location'))) continue;
            if (!fd.isAccessible() || !fd.isFilterable()) continue;
            Schema.DisplayType t = fd.getType();
            if (t != Schema.DisplayType.STRING && t != Schema.DisplayType.PICKLIST) continue;
            cityFields.add(fd.getName());
        }
        if (cityFields.isEmpty()) return;
        for (Integer i = 0; i + 1 < words.size(); i++) {
            if (used[i + 1] || !(words[i] == 'in' || words[i] == 'at' || words[i] == 'from' || words[i] == 'based')) continue;
            String place = words[i + 1];
            if (FILLER.contains(place) || place.length() < 3 || place.isNumeric()) continue;
            List<String> ors = new List<String>();
            String likeVal = '%' + String.escapeSingleQuotes(place) + '%';
            for (String f : cityFields) ors.add(f + ' LIKE \'' + likeVal + '\'');
            p.conditions.add('(' + String.join(ors, ' OR ') + ')');
            p.understood.add('location contains "' + place + '"');
            if (cityFields.size() <= 2) p.extraFields.addAll(cityFields); else p.extraFields.add(cityFields[0]);
            used[i] = true;
            used[i + 1] = true;
            return;
        }
    }

    static final Set<String> MISSING_WORDS = new Set<String>{ 'without', 'missing', 'no', 'blank', 'empty', 'lacking', 'lack' };
    /** Words after a field name that belong to it ("phone number", "LinkedIn URL") or join a list ("or", "and"). */
    static final Set<String> FIELD_TAIL = new Set<String>{ 'number', 'url', 'address', 'id', 'link', 'profile', 'detail', 'value', 'field' };
    static final Set<String> LIST_WORDS = new Set<String>{ 'or', 'and', 'nor', 'a', 'an', 'any', 'the', 'their', 'is', 'are', 'not', 'filled' };

    /**
     * "candidates without email, phone number or LinkedIn URL" (09-12-2026): each named field is blank.
     * A field name is matched on the object's field labels: the label's last word ("Personal Email", "Phone", "LinkedIn"),
     * so "email" covers every email field (all of them must be blank). A list joined by "or" = any one missing;
     * joined only by "and" = all missing. Words that are not a field end the list.
     */
    static void missing(Plan p, List<String> words, Boolean[] used, Map<String, Schema.SObjectField> fmap) {
        for (Integer i = 0; i < words.size(); i++) {
            if (used[i] || !MISSING_WORDS.contains(words[i])) continue;
            List<String> terms = new List<String>();
            List<String> said = new List<String>();
            List<Integer> span = new List<Integer>();
            Boolean sawOr = false, sawAnd = false;
            Integer j = i + 1;
            while (j < words.size() && !used[j]) {
                String w = words[j];
                if (LIST_WORDS.contains(w) || FIELD_TAIL.contains(w)) {
                    if (w == 'or' || w == 'nor') sawOr = true;
                    if (w == 'and') sawAnd = true;
                    span.add(j++);
                    continue;
                }
                List<String> fields = blankableFields(w, fmap);
                if (fields.isEmpty()) break;
                List<String> blanks = new List<String>();
                for (String f : fields) blanks.add(f + ' = null');
                terms.add(blanks.size() == 1 ? blanks[0] : '(' + String.join(blanks, ' AND ') + ')');
                List<String> labels = new List<String>();
                for (String f : fields) labels.add(fmap.get(f.toLowerCase()).getDescribe().getLabel());
                said.add(String.join(labels, ' and ') + (labels.size() == 1 ? ' is' : ' are') + ' blank');
                for (String f : fields) if (p.extraFields.size() < 4 && !p.extraFields.contains(f)) p.extraFields.add(f);
                span.add(j++);
            }
            if (terms.isEmpty()) continue;
            String joiner = (sawAnd && !sawOr) ? ' AND ' : ' OR ';
            p.conditions.add(terms.size() == 1 ? terms[0] : '(' + String.join(terms, joiner) + ')');
            p.understood.add(String.join(said, joiner == ' AND ' ? ' and ' : ' or '));
            used[i] = true;
            for (Integer k : span) used[k] = true;
            return;
        }
    }

    /** Readable, filterable fields whose label ends with the word (email / phone / linkedin / experience / location ...). */
    static List<String> blankableFields(String w, Map<String, Schema.SObjectField> fmap) {
        List<String> out = new List<String>();
        // a field whose whole label is the word ("Amount", "Phone", "LinkedIn") wins over "Expected Amount" / "Original Budget Amount"
        List<String> exact = new List<String>();
        if (w.length() < 3 || FILLER.contains(w)) return out;
        for (Schema.SObjectField f : fmap.values()) {
            Schema.DescribeFieldResult fd = f.getDescribe();
            if (!fd.isAccessible() || !fd.isFilterable() || !fd.isNillable()) continue;
            Schema.DisplayType t = fd.getType();
            if (t == Schema.DisplayType.BOOLEAN || t == Schema.DisplayType.ID) continue;
            List<String> lw = words(fd.getLabel());
            while (lw.size() > 1 && FIELD_TAIL.contains(lw[lw.size() - 1])) lw.remove(lw.size() - 1);
            if (!lw.isEmpty() && lw[lw.size() - 1] == w) out.add(fd.getName());
            if (lw.size() == 1 && lw[0] == w) exact.add(fd.getName());
        }
        if (!exact.isEmpty()) out = exact;
        out.sort();
        return out;
    }

    /** The words that name the object itself ("accounts", "opportunities", "clients") are not leftovers. */
    static void markObjectWords(List<String> words, Boolean[] used, Schema.DescribeSObjectResult d) {
        Set<String> own = new Set<String>(words(d.getLabel() + ' ' + d.getLabelPlural() + ' ' + d.getName().removeEnd('__c').replace('_', ' ')));
        Map<String, Set<String>> extra = new Map<String, Set<String>>{
            'Account' => new Set<String>{ 'client', 'customer', 'company', 'candidate', 'employee', 'contractor', 'partner', 'vendor' },
            'Opportunity' => new Set<String>{ 'deal', 'requirement', 'opening', 'position', 'vacancy', 'job', 'oppty' },
            'Lead' => new Set<String>{ 'prospect' },
            'Case' => new Set<String>{ 'ticket', 'issue' },
            'Contact' => new Set<String>{ 'person', 'people' }
        };
        if (extra.containsKey(d.getName())) own.addAll(extra.get(d.getName()));
        for (Integer i = 0; i < words.size(); i++) if (own.contains(words[i])) used[i] = true;
    }

    // =====================================================================
    // Helpers
    // =====================================================================

    /** Lower case, split on anything but letters and digits, simple singular form. */
    @TestVisible
    static List<String> words(String s) {
        List<String> out = new List<String>();
        if (s == null) return out;
        for (String w : s.toLowerCase().split('[^a-z0-9]+')) {
            if (w == '') continue;
            out.add(singular(w));
        }
        return out;
    }

    static String singular(String w) {
        if (w.length() <= 3 || w.endsWith('ss') || w.endsWith('us') || w.endsWith('is') || w.endsWith('as') || w == 'sales' || w == 'news') return w;
        if (w.endsWith('ies')) return w.left(w.length() - 3) + 'y';
        if (w.endsWith('ches') || w.endsWith('shes') || w.endsWith('xes') || w.endsWith('sses')) return w.left(w.length() - 2);
        if (w.endsWith('s')) return w.left(w.length() - 1);
        return w;
    }

    /** Index where phrase starts in words (all positions still unused), or -1. */
    static Integer find(List<String> words, Boolean[] used, List<String> phrase) {
        for (Integer i = 0; i + phrase.size() <= words.size(); i++) {
            Boolean ok = true;
            for (Integer j = 0; j < phrase.size(); j++) {
                if (used[i + j] || words[i + j] != phrase[j]) { ok = false; break; }
            }
            if (ok) return i;
        }
        return -1;
    }

    static void mark(Boolean[] used, Integer at, Integer len) {
        for (Integer i = at; i < at + len && i < used.size(); i++) used[i] = true;
    }

    /** "Account.Name" or a field the user can read. */
    static Boolean readable(String path, Map<String, Schema.SObjectField> fmap) {
        if (path.contains('.')) {
            String rel = path.substringBefore('.');
            String idField = rel == 'RecordType' ? 'recordtypeid' : (rel.endsWith('__r') ? rel.replace('__r', '__c') : rel + 'Id').toLowerCase();
            Schema.SObjectField f = fmap.get(idField);
            return f != null && f.getDescribe().isAccessible();
        }
        Schema.SObjectField f = fmap.get(path.toLowerCase());
        return f != null && f.getDescribe().isAccessible();
    }
}