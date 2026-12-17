/**
 * 17-12-2026: "create an account for Direct Customers", "edit account TechSolutions", "delete lead Ravi" in Magic Search.
 * Rules only - no AI. Nothing is changed here without the user: create and edit open the record form
 * (Candidate Matching's own screens for accounts, opportunities and leads), and delete runs only after the user
 * confirms it on screen, with the user's own access (USER_MODE), to the Recycle Bin.
 */
public with sharing class MagicSearchActions {

    private static final Pattern CREATE_WORDS = Pattern.compile('(?i)\\b(create|add|insert|register)\\b');
    private static final Pattern EDIT_WORDS = Pattern.compile('(?i)\\b(update|edit|modify|change|rename)\\b');
    private static final Pattern DELETE_WORDS = Pattern.compile('(?i)\\b(delete|remove|erase)\\b');
    /** words that are not part of the record's name */
    private static final Set<String> FILLER = new Set<String>{
        'create', 'add', 'insert', 'register', 'update', 'edit', 'modify', 'change', 'rename', 'delete', 'remove', 'erase',
        'a', 'an', 'the', 'one', 'new', 'record', 'records', 'for', 'with', 'of', 'type', 'types', 'equal', 'equals', 'to',
        'is', 'as', 'called', 'named', 'name', 'please', 'can', 'you', 'i', 'want', 'need', 'would', 'like', 'me', 'my',
        'this', 'that', 'it', 'in', 'on', 'under', 'details', 'detail', 'info', 'information', 'from', 'org', 'salesforce'
    };
    private static final Integer MAX_MATCHES = 5;
    private static final Pattern QUESTION_START = Pattern.compile(
        '(?i)^(how|what|which|who|whom|whose|when|where|why|show|list|find|count|get|give|display|did|do|does|is|are|was|were)\\b');

    public class Match {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String detail;
    }

    public class ActionPlan {
        /** create | edit | delete */
        @AuraEnabled public String action;
        @AuraEnabled public String objectApiName;
        @AuraEnabled public String objectLabel;
        @AuraEnabled public String recordTypeId;
        @AuraEnabled public String recordTypeDeveloperName;
        @AuraEnabled public String recordTypeLabel;
        /** edit / delete: the name searched for, and the records found */
        @AuraEnabled public String nameSearched;
        @AuraEnabled public List<Match> matches = new List<Match>();
        @AuraEnabled public String message;
    }

    /** The action the question asks for, or null when it is a search. The verb must come in the first six words. */
    public static ActionPlan detect(String question) {
        if (String.isBlank(question)) return null;
        String head = String.join(firstWords(question, 6), ' ');
        String action = DELETE_WORDS.matcher(head).find() ? 'delete'
            : EDIT_WORDS.matcher(head).find() ? 'edit'
            : CREATE_WORDS.matcher(head).find() ? 'create' : null;
        if (action == null) return null;
        // a question about records ("how many leads did we add this week?") is a search, not an action
        if (QUESTION_START.matcher(question.trim()).find()) return null;
        List<String> objects = DataAskService.pickObjects(question);
        if (objects.isEmpty()) return null;

        ActionPlan a = new ActionPlan();
        a.action = action;
        a.objectApiName = objects[0];
        Schema.DescribeSObjectResult d = Schema.getGlobalDescribe().get(a.objectApiName.toLowerCase()).getDescribe(SObjectDescribeOptions.DEFERRED);
        a.objectLabel = d.getLabel();
        MagicSearchRules.Plan rules = MagicSearchRules.parse(question, objects);
        if (rules != null && rules.recordTypeDeveloperName != null && rules.objectApiName == a.objectApiName) {
            a.recordTypeDeveloperName = rules.recordTypeDeveloperName;
            a.recordTypeLabel = rules.recordTypeLabel;
            Schema.RecordTypeInfo rt = d.getRecordTypeInfosByDeveloperName().get(rules.recordTypeDeveloperName);
            if (rt != null) a.recordTypeId = rt.getRecordTypeId();
        }

        if (action == 'create') {
            if (!d.isCreateable()) return refuse(a, 'You do not have access to create ' + d.getLabelPlural() + '.');
            a.message = 'Create a new ' + a.objectLabel + (a.recordTypeLabel == null ? '' : ' (' + a.recordTypeLabel + ')') + '.';
            return a;
        }
        if (action == 'edit' && !d.isUpdateable()) return refuse(a, 'You do not have access to edit ' + d.getLabelPlural() + '.');
        if (action == 'delete' && !d.isDeletable()) return refuse(a, 'You do not have access to delete ' + d.getLabelPlural() + '.');
        a.nameSearched = nameIn(question, a);
        if (String.isBlank(a.nameSearched)) {
            a.message = 'Which ' + a.objectLabel + '? Add its name, for example "' + action + ' ' + a.objectLabel.toLowerCase() + ' TechSolutions".';
            return a;
        }
        findMatches(a, d);
        String verb = action == 'edit' ? 'edit' : 'delete';
        a.message = a.matches.isEmpty()
            ? 'No ' + a.objectLabel + ' named "' + a.nameSearched + '" was found that you can see.'
            : (a.matches.size() == 1 ? 'Found 1 ' + a.objectLabel : 'Found ' + a.matches.size() + ' ' + d.getLabelPlural())
                + ' for "' + a.nameSearched + '". Pick the one to ' + verb + '.';
        return a;
    }

    /** Delete one record the user picked and confirmed on screen; with the user's own access, to the Recycle Bin. */
    @AuraEnabled
    public static String deleteRecord(Id recordId) {
        if (recordId == null) throw error('Please pick a record.');
        try {
            Database.DeleteResult r = Database.delete(recordId, true, AccessLevel.USER_MODE);
            return r.getId();
        } catch (DmlException e) {
            throw error(e.getDmlMessage(0));
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MagicSearchActions', 'deleteRecord');
            throw error('The record could not be deleted: ' + e.getMessage());
        }
    }

    // ---------------------------------------------------------------------

    private static List<String> firstWords(String question, Integer n) {
        List<String> out = new List<String>();
        for (String w : question.toLowerCase().split('[^a-z0-9]+')) {
            if (String.isBlank(w)) continue;
            out.add(w);
            if (out.size() == n) break;
        }
        return out;
    }

    /** The words left after the verb, the object's own words, the record type and the filler words. */
    @TestVisible
    private static String nameIn(String question, ActionPlan a) {
        Set<String> skip = new Set<String>(FILLER);
        for (String label : new List<String>{ a.objectLabel, a.objectApiName, a.recordTypeLabel, a.recordTypeDeveloperName }) {
            if (label == null) continue;
            for (String w : label.toLowerCase().replace('__c', '').split('[^a-z0-9]+')) {
                if (String.isBlank(w)) continue;
                skip.add(w);
                skip.add(w + 's');
                skip.add(w.removeEnd('s'));
            }
        }
        Schema.DescribeSObjectResult d = Schema.getGlobalDescribe().get(a.objectApiName.toLowerCase()).getDescribe(SObjectDescribeOptions.DEFERRED);
        for (String w : d.getLabelPlural().toLowerCase().split('[^a-z0-9]+')) skip.add(w);
        List<String> kept = new List<String>();
        for (String w : question.split('[^A-Za-z0-9.&\'-]+')) {
            if (String.isBlank(w) || skip.contains(w.toLowerCase())) continue;
            kept.add(w);
        }
        return String.join(kept, ' ').trim();
    }

    private static void findMatches(ActionPlan a, Schema.DescribeSObjectResult d) {
        String nameField = 'Name';
        for (Schema.SObjectField f : d.fields.getMap().values()) {
            Schema.DescribeFieldResult fd = f.getDescribe();
            if (fd.isNameField()) {
                nameField = fd.getName();
                break;
            }
        }
        String extra = a.objectApiName == 'Account' || a.objectApiName == 'Opportunity' ? ', RecordType.Name' : '';
        String term = a.nameSearched.replaceAll('([\\\\?&|!{}\\[\\]()^~*:"\'+\\-])', '\\\\$1');
        String sosl = 'FIND \'' + term + '*\' IN NAME FIELDS RETURNING ' + a.objectApiName + '(Id, ' + nameField + extra
            + (a.recordTypeId == null ? '' : ' WHERE RecordTypeId = \'' + String.escapeSingleQuotes(a.recordTypeId) + '\'')
            + ' ORDER BY LastModifiedDate DESC) LIMIT ' + MAX_MATCHES;
        for (SObject r : Search.query(sosl, AccessLevel.USER_MODE)[0]) {
            Match m = new Match();
            m.id = r.Id;
            m.name = String.valueOf(r.get(nameField));
            if (extra != '' && r.getSObject('RecordType') != null) m.detail = String.valueOf(r.getSObject('RecordType').get('Name'));
            a.matches.add(m);
        }
    }

    private static ActionPlan refuse(ActionPlan a, String message) {
        a.message = message;
        a.action = 'none';
        return a;
    }

    private static AuraHandledException error(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}
