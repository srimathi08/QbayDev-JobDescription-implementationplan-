/**
 * Magic Search: questions about how the org is set up (16-12-2026).
 *
 * Read by rules from the question, answered from the org's own setup, no AI call:
 *   everyone   - objects, fields (all / required / custom), picklist values, record types, list views, reports,
 *                dashboards, email templates
 *   admins     - users, profiles, roles, permission sets, queues and public groups, flows, Apex classes and
 *                triggers, licences, org details and limits (System Administrator and Qbay Admin profiles only)
 * Everything runs with the user's own access (describe isAccessible, SOQL in USER_MODE).
 * Setup that Apex cannot read without the Tooling API (validation rules, page layouts, Lightning pages,
 * custom labels, field permissions) gets a clear "open Setup" message instead of a wrong answer.
 */
public with sharing class OrgSetupService {

    public static final Set<String> ADMIN_PROFILES = new Set<String>{ 'System Administrator', 'Qbay Admin' };
    static final Integer MAX_ROWS = 500;
    @TestVisible static Boolean adminOverride;

    /** What the question asks for. */
    public class Topic {
        public String key;           // OBJECTS, FIELDS, PICKLIST, RECORD_TYPES, LIST_VIEWS, REPORTS, DASHBOARDS, EMAIL_TEMPLATES,
                                     // USERS, PROFILES, ROLES, PERMISSION_SETS, QUEUES, GROUPS, FLOWS, APEX_CLASSES, APEX_TRIGGERS,
                                     // LICENSES, ORG, UNSUPPORTED
        public String objectApiName; // for FIELDS, PICKLIST, RECORD_TYPES, LIST_VIEWS
        public Boolean adminOnly = false;
        public Boolean requiredOnly = false;
        public Boolean customOnly = false;
        public Boolean activeOnly = false;
        public String setupHint;     // UNSUPPORTED: where to look in Setup
        public String question = ' '; // the question, lower case, padded with spaces (picks the named picklist field)
    }

    // ---------------------------------------------------------------------
    // 1. Reading the question
    // ---------------------------------------------------------------------

    /** Words that make a question about candidates / employees, not about org users, profiles, roles or Apex. */
    static final Pattern PEOPLE_WORDS = Pattern.compile(
        '(?i)\\b(candidates?|employees?|contractors?|resumes?|cvs?|developers?|engineers?|consultants?|skills?|skilled|experience|experienced|knows?|fresher)\\b');
    /** A request for a list or a count. */
    static final String ASK = '(what|which|list|show|give|display|tell|all|available|how many|count|number of|get|find)';

    static final List<String> UNSUPPORTED_KEYS = new List<String>{
        'validation rules?', 'page layouts?', 'layouts', 'lightning (record )?pages?', 'flexipages?', 'custom labels?',
        'field[- ]level security', 'fls', 'field permissions?', 'sharing rules?', 'approval process(es)?', 'workflow rules?',
        'custom metadata', 'installed packages?', 'static resources?', 'lightning components?', 'lwc components?'
    };

    @TestVisible
    static Pattern rx(String p) {
        return Pattern.compile('(?i)' + p);
    }

    /** The setup topic of the question, or null when it is not a setup question. */
    public static Topic detect(String question) {
        Topic t = detectTopic(question);
        if (t != null) t.question = ' ' + question.toLowerCase().replaceAll('[^a-z0-9]+', ' ').trim() + ' ';
        return t;
    }

    static Topic detectTopic(String question) {
        if (String.isBlank(question)) return null;
        String q = ' ' + question.toLowerCase().normalizeSpace() + ' ';
        Boolean people = PEOPLE_WORDS.matcher(q).find();
        Boolean asks = rx('\\b' + ASK + '\\b').matcher(q).find();

        // things Apex cannot read: say where to look
        for (String u : UNSUPPORTED_KEYS) {
            if (rx('\\b' + u + '\\b').matcher(q).find() && !people) {
                Topic t = newTopic('UNSUPPORTED', false);
                t.objectApiName = firstObject(q, u);
                t.setupHint = unsupportedHint(u, t.objectApiName);
                return t;
            }
        }
        // org details, limits, storage, licences (admins)
        if (rx('\\b(org|organi[sz]ation|salesforce|sandbox)\\s+(details?|info|information|limits?|edition|type|name|id|summary)\\b').matcher(q).find()
            || rx('\\b(org|api|data|file)\\s+(limits?|storage|usage)\\b').matcher(q).find()
            || rx('\\b(storage|api (calls|requests))\\b').matcher(q).find()) {
            return newTopic('ORG', true);
        }
        if (rx('\\blicen[cs]es?\\b').matcher(q).find()) return newTopic('LICENSES', true);
        // record types
        if (rx('(\\b' + ASK + '\\b.*\\brecord\\s*types\\b)|(\\brecord\\s*types\\s+(of|for|on|in|used|we|are)\\b)').matcher(q).find()) {
            String obj = objectFor(q, 'record\\s*types?');
            if (namesOneRecordType(q, obj)) return null;
            Topic t = newTopic('RECORD_TYPES', false);
            t.objectApiName = obj;
            return t;
        }
        // picklist values, stages, statuses
        if (rx('\\b(picklists?|pick lists?|drop\\s*downs?|picklist values|values of|values for|options for|options of)\\b').matcher(q).find()
            || (asks && rx('\\b(stages|statuses|status values|stage values|stage names|types of)\\b').matcher(q).find() && !people)) {
            Topic t = newTopic('PICKLIST', false);
            t.objectApiName = objectFor(q, 'picklists?|pick lists?|drop\\s*downs?|values?|options?|stages?|status(es)?');
            return t;
        }
        // fields
        if (rx('\\bfields?\\b').matcher(q).find() && (asks || rx('\\bfields?\\s+(of|on|in|for)\\b').matcher(q).find()) && !people) {
            Topic t = newTopic('FIELDS', false);
            t.objectApiName = objectFor(q, 'fields?|required|mandatory|custom');
            t.requiredOnly = rx('\\b(required|mandatory)\\b').matcher(q).find();
            t.customOnly = rx('\\bcustom\\b').matcher(q).find();
            return t;
        }
        // objects
        if (rx('\\b(objects|tables|entities)\\b').matcher(q).find() && (asks || rx('\\bcustom objects\\b').matcher(q).find())) {
            Topic t = newTopic('OBJECTS', false);
            t.customOnly = rx('\\bcustom\\b').matcher(q).find();
            return t;
        }
        if (rx('\\blist\\s*views?\\b').matcher(q).find()) {
            Topic t = newTopic('LIST_VIEWS', false);
            t.objectApiName = firstObject(q, 'list\\s*views?');
            return t;
        }
        if (rx('\\b(e-?mail|mail)\\s+templates?\\b').matcher(q).find()) return newTopic('EMAIL_TEMPLATES', false);
        if (asks && rx('\\breports\\b').matcher(q).find() && !people) return newTopic('REPORTS', false);
        if (asks && rx('\\bdashboards\\b').matcher(q).find() && !people) return newTopic('DASHBOARDS', false);
        // admin topics
        if (rx('\\bpermission\\s*sets?\\b').matcher(q).find()) return newTopic('PERMISSION_SETS', true);
        if (rx('\\bqueues?\\b').matcher(q).find()) return newTopic('QUEUES', true);
        if (rx('\\bpublic\\s+groups?\\b').matcher(q).find()) return newTopic('GROUPS', true);
        if (rx('\\b(flows?|process builders?|automations?)\\b').matcher(q).find() && (asks || rx('\\b(active|inactive)\\s+flows\\b').matcher(q).find()) && !people) {
            Topic t = newTopic('FLOWS', true);
            t.activeOnly = rx('\\bactive\\b').matcher(q).find() && !rx('\\binactive\\b').matcher(q).find();
            return t;
        }
        if (rx('\\bapex\\s+triggers?\\b|\\btriggers\\b').matcher(q).find() && asks && !people) return newTopic('APEX_TRIGGERS', true);
        if (rx('\\bapex\\s+class(es)?\\b|\\bapex\\s+code\\b').matcher(q).find() && asks && !people) return newTopic('APEX_CLASSES', true);
        if (rx('\\buser\\s+roles?\\b|\\brole\\s+hierarchy\\b|\\broles\\s+(in|of)\\s+(the\\s+)?(org|salesforce|organi[sz]ation|company)\\b').matcher(q).find()
            || (asks && rx('\\broles\\b').matcher(q).find() && rx('\\b(org|salesforce|users?|hierarchy)\\b').matcher(q).find() && !people)) {
            return newTopic('ROLES', true);
        }
        if (asks && rx('\\bprofiles\\b').matcher(q).find() && !people && !rx('\\b(candidate|linkedin)\\b').matcher(q).find()) {
            return newTopic('PROFILES', true);
        }
        if (asks && rx('\\busers\\b').matcher(q).find() && !people) {
            Topic t = newTopic('USERS', true);
            t.activeOnly = rx('\\bactive\\b').matcher(q).find() && !rx('\\binactive\\b').matcher(q).find();
            return t;
        }
        return null;
    }

    static Topic newTopic(String key, Boolean adminOnly) {
        Topic t = new Topic();
        t.key = key;
        t.adminOnly = adminOnly;
        return t;
    }

    /** The object the question names (without the topic words); Accounts when none for record types, null otherwise. */
    static String objectFor(String q, String topicWords) {
        String obj = firstObject(q, topicWords);
        return obj;
    }

    static String firstObject(String q, String topicWords) {
        List<String> objects = DataAskService.pickObjects(q.replaceAll('(?i)\\b(' + topicWords + ')\\b', ' '));
        return objects.isEmpty() ? null : objects[0];
    }

    /** "show me the Direct Customers record types records" asks for records of one record type, not for the list. */
    static Boolean namesOneRecordType(String q, String obj) {
        String norm = ' ' + q.replaceAll('[^a-z0-9]+', ' ').trim() + ' ';
        Schema.SObjectType t = Schema.getGlobalDescribe().get((obj == null ? 'Account' : obj).toLowerCase());
        if (t == null) return false;
        for (Schema.RecordTypeInfo info : t.getDescribe().getRecordTypeInfos()) {
            if (info.isMaster()) continue;
            if (norm.contains(' ' + info.getName().toLowerCase().replaceAll('[^a-z0-9]+', ' ').trim() + ' ')) return true;
        }
        return false;
    }

    static String unsupportedHint(String key, String obj) {
        String place = obj == null ? 'Setup' : 'Setup > Object Manager > ' + labelOf(obj);
        if (key.startsWith('validation')) return place + ' > Validation Rules';
        if (key.contains('layout')) return place + ' > Page Layouts';
        if (key.startsWith('lightning (record') || key.startsWith('flexipage')) return place + ' > Lightning Record Pages';
        if (key.startsWith('custom label')) return 'Setup > Custom Labels';
        if (key.startsWith('field') || key == 'fls') return place + ' > Fields & Relationships > (field) > Set Field-Level Security';
        if (key.startsWith('sharing')) return 'Setup > Sharing Settings';
        if (key.startsWith('approval')) return 'Setup > Approval Processes';
        if (key.startsWith('workflow')) return 'Setup > Workflow Rules (or Flows)';
        if (key.startsWith('custom metadata')) return 'Setup > Custom Metadata Types';
        if (key.startsWith('installed')) return 'Setup > Installed Packages';
        if (key.startsWith('static')) return 'Setup > Static Resources';
        return 'Setup > Lightning Components';
    }

    static String labelOf(String obj) {
        Schema.SObjectType t = Schema.getGlobalDescribe().get(obj.toLowerCase());
        return t == null ? obj : t.getDescribe(SObjectDescribeOptions.DEFERRED).getLabel();
    }

    /** One line for the "understood" text shown before the answer. */
    public static String understoodText(Topic t) {
        String obj = t.objectApiName == null ? null : labelOf(t.objectApiName);
        switch on t.key {
            when 'OBJECTS' { return 'Listing the ' + (t.customOnly ? 'custom ' : '') + 'objects in the org.'; }
            when 'FIELDS' { return 'Listing the ' + (t.requiredOnly ? 'required ' : '') + (t.customOnly ? 'custom ' : '') + 'fields of ' + (obj == null ? 'an object' : obj) + '.'; }
            when 'PICKLIST' { return 'Listing picklist values' + (obj == null ? '.' : ' of ' + obj + '.'); }
            when 'RECORD_TYPES' { return 'Listing the record types of ' + (obj == null ? 'Account' : obj) + '.'; }
            when 'UNSUPPORTED' { return 'Magic Search cannot read this part of the setup.'; }
            when else { return 'Reading the org setup: ' + t.key.replace('_', ' ').toLowerCase() + '.'; }
        }
    }

    // ---------------------------------------------------------------------
    // 2. Answering
    // ---------------------------------------------------------------------

    @TestVisible
    static Boolean isAdmin() {
        if (adminOverride != null) return adminOverride;
        List<Profile> p = [SELECT Name FROM Profile WHERE Id = :UserInfo.getProfileId() LIMIT 1];
        return !p.isEmpty() && ADMIN_PROFILES.contains(p[0].Name);
    }

    public static DataAskService.Answer answer(Topic t) {
        if (t.key == 'UNSUPPORTED') {
            throw error('Magic Search cannot read this part of the setup yet. You can see it in ' + t.setupHint + '.');
        }
        if (t.adminOnly && !isAdmin()) {
            throw error('Only Salesforce admins (System Administrator, Qbay Admin) can see this org setup. Please ask your admin.');
        }
        DataAskService.Answer a = new DataAskService.Answer();
        a.usedAi = false;
        a.source = 'setup';
        a.setupTopic = t.key;
        switch on t.key {
            when 'OBJECTS' { objects(a, t); }
            when 'FIELDS' { fields(a, t); }
            when 'PICKLIST' { picklists(a, t); }
            when 'RECORD_TYPES' { recordTypes(a, t.objectApiName == null ? 'Account' : t.objectApiName); }
            when 'LIST_VIEWS' { listViews(a, t); }
            when 'REPORTS' {
                run(a, 'Reports', 'SELECT Id, Name, FolderName, Format, LastRunDate, LastModifiedDate FROM Report ORDER BY Name',
                    new List<String>{ 'Name:Report:name', 'FolderName:Folder:text', 'Format:Format:text', 'LastRunDate:Last run:datetime', 'LastModifiedDate:Last modified:datetime' });
            }
            when 'DASHBOARDS' {
                run(a, 'Dashboards', 'SELECT Id, Title, FolderName, LastModifiedDate FROM Dashboard ORDER BY Title',
                    new List<String>{ 'Title:Dashboard:name', 'FolderName:Folder:text', 'LastModifiedDate:Last modified:datetime' });
            }
            when 'EMAIL_TEMPLATES' {
                run(a, 'Email templates', 'SELECT Id, Name, DeveloperName, TemplateType, IsActive, Folder.Name, LastModifiedDate FROM EmailTemplate ORDER BY Name',
                    new List<String>{ 'Name:Template:name', 'DeveloperName:API name:text', 'TemplateType:Type:text', 'IsActive:Active:boolean', 'Folder.Name:Folder:text' });
            }
            when 'USERS' {
                run(a, t.activeOnly ? 'Active users' : 'Users',
                    'SELECT Id, Name, Username, Email, Profile.Name, UserRole.Name, IsActive, LastLoginDate FROM User WHERE UserType = \'Standard\''
                        + (t.activeOnly ? ' AND IsActive = true' : '') + ' ORDER BY Name',
                    new List<String>{ 'Name:User:name', 'Username:Username:text', 'Email:Email:text', 'Profile.Name:Profile:text', 'UserRole.Name:Role:text', 'IsActive:Active:boolean', 'LastLoginDate:Last login:datetime' });
            }
            when 'PROFILES' {
                run(a, 'Profiles', 'SELECT Id, Name, UserLicense.Name, UserType, LastModifiedDate FROM Profile ORDER BY Name',
                    new List<String>{ 'Name:Profile:name', 'UserLicense.Name:Licence:text', 'UserType:User type:text', 'LastModifiedDate:Last modified:datetime' });
            }
            when 'ROLES' {
                run(a, 'Roles', 'SELECT Id, Name, DeveloperName, ParentRole.Name FROM UserRole ORDER BY Name',
                    new List<String>{ 'Name:Role:name', 'DeveloperName:API name:text', 'ParentRole.Name:Reports to:text' });
            }
            when 'PERMISSION_SETS' {
                run(a, 'Permission sets', 'SELECT Id, Label, Name, Description, LastModifiedDate FROM PermissionSet WHERE IsOwnedByProfile = false AND NamespacePrefix = null ORDER BY Label',
                    new List<String>{ 'Label:Permission set:name', 'Name:API name:text', 'Description:Description:text', 'LastModifiedDate:Last modified:datetime' });
            }
            when 'QUEUES' {
                run(a, 'Queues', 'SELECT Id, Name, DeveloperName, Email FROM Group WHERE Type = \'Queue\' ORDER BY Name',
                    new List<String>{ 'Name:Queue:name', 'DeveloperName:API name:text', 'Email:Email:text' });
            }
            when 'GROUPS' {
                run(a, 'Public groups', 'SELECT Id, Name, DeveloperName FROM Group WHERE Type = \'Regular\' ORDER BY Name',
                    new List<String>{ 'Name:Group:name', 'DeveloperName:API name:text' });
            }
            when 'FLOWS' {
                run(a, t.activeOnly ? 'Active flows' : 'Flows',
                    'SELECT Id, Label, ApiName, ProcessType, IsActive, LastModifiedDate FROM FlowDefinitionView'
                        + (t.activeOnly ? ' WHERE IsActive = true' : '') + ' ORDER BY Label',
                    new List<String>{ 'Label:Flow:text', 'ApiName:API name:text', 'ProcessType:Type:text', 'IsActive:Active:boolean', 'LastModifiedDate:Last modified:datetime' });
            }
            when 'APEX_CLASSES' {
                run(a, 'Apex classes', 'SELECT Id, Name, ApiVersion, Status, LastModifiedDate, LastModifiedBy.Name FROM ApexClass WHERE NamespacePrefix = null ORDER BY Name',
                    new List<String>{ 'Name:Class:name', 'ApiVersion:API version:number', 'Status:Status:text', 'LastModifiedBy.Name:Last modified by:text', 'LastModifiedDate:Last modified:datetime' });
            }
            when 'APEX_TRIGGERS' {
                run(a, 'Apex triggers', 'SELECT Id, Name, TableEnumOrId, Status, LastModifiedDate FROM ApexTrigger WHERE NamespacePrefix = null ORDER BY Name',
                    new List<String>{ 'Name:Trigger:name', 'TableEnumOrId:Object:text', 'Status:Status:text', 'LastModifiedDate:Last modified:datetime' });
            }
            when 'LICENSES' {
                run(a, 'User licences', 'SELECT Id, Name, Status, TotalLicenses, UsedLicenses FROM UserLicense ORDER BY Name',
                    new List<String>{ 'Name:Licence:text', 'Status:Status:text', 'TotalLicenses:Total:number', 'UsedLicenses:Used:number' });
            }
            when 'ORG' { org(a); }
        }
        a.understood = understoodText(t) + ' Read from the org setup, no AI call.';
        a.note = a.understood;
        if (a.totalCount == null) a.totalCount = a.rows.size();
        return a;
    }

    /** Runs a setup query in user mode and fills the table. Columns: 'path:Label:type'. */
    static void run(DataAskService.Answer a, String title, String soql, List<String> cols) {
        a.title = title;
        a.soql = soql + ' LIMIT ' + MAX_ROWS;
        a.objectApiName = soql.substringAfter(' FROM ').substringBefore(' ').trim();
        a.objectLabel = title;
        List<SObject> recs;
        try {
            recs = Database.query(a.soql, AccessLevel.USER_MODE);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'OrgSetupService', 'run: ' + a.soql.left(200));
            throw error('This setup could not be read with your access: ' + e.getMessage().left(200));
        }
        for (String c : cols) {
            List<String> parts = c.split(':');
            a.columns.add(column(parts[0].replace('.', '_'), parts[1], parts[2]));
        }
        String baseUrl = '/';
        for (SObject r : recs) {
            Map<String, Object> row = new Map<String, Object>{ 'Id' => r.Id, 'recordUrl' => baseUrl + r.Id };
            for (String c : cols) {
                String path = c.split(':')[0];
                row.put(path.replace('.', '_'), valueOf(r, path));
            }
            a.rows.add(row);
        }
        a.totalCount = recs.size();
    }

    static Object valueOf(SObject r, String path) {
        if (!path.contains('.')) return r.get(path);
        SObject parent = r.getSObject(path.substringBefore('.'));
        return parent == null ? null : parent.get(path.substringAfter('.'));
    }

    static DataAskService.Column column(String fieldName, String label, String type) {
        DataAskService.Column c = new DataAskService.Column();
        c.fieldName = fieldName;
        c.label = label;
        c.type = type;
        return c;
    }

    static Schema.DescribeSObjectResult describeOf(String obj, String what) {
        if (obj == null) {
            throw error('Which object? For example "' + what + ' of Opportunity" or "' + what + ' of Job Description".');
        }
        return Schema.getGlobalDescribe().get(obj.toLowerCase()).getDescribe();
    }

    // objects the user can see (no history, share, feed, change-event or other system objects)
    static void objects(DataAskService.Answer a, Topic t) {
        a.title = t.customOnly ? 'Custom objects' : 'Objects';
        a.soql = 'Read from the org object list (Schema describe).';
        a.columns.add(column('Label', 'Object', 'text'));
        a.columns.add(column('ApiName', 'API name', 'text'));
        a.columns.add(column('Custom', 'Custom', 'boolean'));
        List<String> names = new List<String>();
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        for (String k : gd.keySet()) {
            if (k.endsWith('history') || k.endsWith('share') || k.endsWith('feed') || k.endsWith('changeevent') || k.endsWith('__mdt')
                || k.endsWith('__e') || k.endsWith('__x') || k.endsWith('__b') || k.endsWith('__dll') || k.endsWith('__dlm') || k.endsWith('__kav')) continue;
            if (t.customOnly && !k.endsWith('__c')) continue;
            names.add(k);
        }
        names.sort();
        for (String k : names) {
            Schema.DescribeSObjectResult d = gd.get(k).getDescribe(SObjectDescribeOptions.DEFERRED);
            if (!d.isAccessible() || !d.isQueryable() || !d.isSearchable() && !d.isCustom()) continue;
            if (!t.customOnly && !d.isCustom() && !d.isCreateable()) continue;
            a.rows.add(new Map<String, Object>{ 'Id' => d.getName(), 'Label' => d.getLabel(), 'ApiName' => d.getName(), 'Custom' => d.isCustom() });
            if (a.rows.size() >= MAX_ROWS) break;
        }
        a.totalCount = a.rows.size();
    }

    static void fields(DataAskService.Answer a, Topic t) {
        Schema.DescribeSObjectResult d = describeOf(t.objectApiName, 'fields');
        a.objectApiName = d.getName();
        a.objectLabel = d.getLabelPlural();
        a.title = ((t.requiredOnly ? 'required ' : '') + (t.customOnly ? 'custom ' : '') + 'fields of ' + d.getLabel()).capitalize();
        a.soql = 'Read from the setup (describe) of ' + d.getName() + '.';
        a.columns.add(column('Label', 'Field', 'text'));
        a.columns.add(column('ApiName', 'API name', 'text'));
        a.columns.add(column('Type', 'Type', 'text'));
        a.columns.add(column('Required', 'Required', 'boolean'));
        a.columns.add(column('Custom', 'Custom', 'boolean'));
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        for (Schema.SObjectField f : d.fields.getMap().values()) {
            Schema.DescribeFieldResult fd = f.getDescribe();
            if (!fd.isAccessible()) continue;
            Boolean required = fd.isCreateable() && !fd.isNillable() && !fd.isDefaultedOnCreate();
            if (t.requiredOnly && !required) continue;
            if (t.customOnly && !fd.isCustom()) continue;
            rows.add(new Map<String, Object>{
                'Id' => fd.getName(), 'Label' => fd.getLabel(), 'ApiName' => fd.getName(),
                'Type' => String.valueOf(fd.getType()).toLowerCase(), 'Required' => required, 'Custom' => fd.isCustom()
            });
        }
        sortRows(rows, 'Label');
        a.rows.addAll(rows);
        a.totalCount = rows.size();
    }

    static void picklists(DataAskService.Answer a, Topic t) {
        Schema.DescribeSObjectResult d = describeOf(t.objectApiName, 'picklist values');
        a.objectApiName = d.getName();
        a.objectLabel = d.getLabelPlural();
        List<Schema.DescribeFieldResult> pick = new List<Schema.DescribeFieldResult>();
        for (Schema.SObjectField f : d.fields.getMap().values()) {
            Schema.DescribeFieldResult fd = f.getDescribe();
            if (!fd.isAccessible()) continue;
            if (fd.getType() == Schema.DisplayType.PICKLIST || fd.getType() == Schema.DisplayType.MULTIPICKLIST) pick.add(fd);
        }
        // the picklist the question names (longest label first); all picklists of the object when none is named
        String questionText = t.question;
        Schema.DescribeFieldResult chosen = null;
        Integer best = 0;
        for (Schema.DescribeFieldResult fd : pick) {
            String label = fd.getLabel().toLowerCase();
            String api = fd.getName().toLowerCase().removeEnd('__c').replace('_', ' ');
            for (String cand : new List<String>{ label, api, label.removeEnd('s') }) {
                if (cand.length() > best && questionText.contains(' ' + cand + ' ') ) {
                    chosen = fd;
                    best = cand.length();
                }
            }
        }
        if (chosen == null) {
            for (Schema.DescribeFieldResult fd : pick) {
                if ((questionText.contains(' stage') && fd.getName().containsIgnoreCase('stage'))
                    || (questionText.contains(' status') && fd.getName().containsIgnoreCase('status'))) {
                    chosen = fd;
                    break;
                }
            }
        }
        List<Schema.DescribeFieldResult> use = chosen != null ? new List<Schema.DescribeFieldResult>{ chosen } : pick;
        a.title = chosen != null ? chosen.getLabel() + ' values (' + d.getLabel() + ')' : 'Picklist values of ' + d.getLabel();
        a.soql = 'Read from the setup (describe) of ' + d.getName() + (chosen != null ? '.' + chosen.getName() : '') + '.';
        a.columns.add(column('Field', 'Field', 'text'));
        a.columns.add(column('Value', 'Value', 'text'));
        a.columns.add(column('ApiValue', 'API value', 'text'));
        a.columns.add(column('Default', 'Default', 'boolean'));
        for (Schema.DescribeFieldResult fd : use) {
            for (Schema.PicklistEntry e : fd.getPicklistValues()) {
                if (!e.isActive()) continue;
                a.rows.add(new Map<String, Object>{
                    'Id' => fd.getName() + ':' + e.getValue(), 'Field' => fd.getLabel(), 'Value' => e.getLabel(),
                    'ApiValue' => e.getValue(), 'Default' => e.isDefaultValue()
                });
                if (a.rows.size() >= MAX_ROWS) break;
            }
        }
        a.totalCount = a.rows.size();
    }

    static void recordTypes(DataAskService.Answer a, String obj) {
        Schema.DescribeSObjectResult d = Schema.getGlobalDescribe().get(obj.toLowerCase()).getDescribe();
        Map<Id, Schema.RecordTypeInfo> infos = d.getRecordTypeInfosById();
        a.objectApiName = d.getName();
        a.objectLabel = d.getLabelPlural();
        a.title = 'Record types of ' + a.objectLabel;
        String objName = d.getName();
        a.soql = 'SELECT Id, Name, DeveloperName, IsActive, Description FROM RecordType WHERE SobjectType = \'' + objName + '\' ORDER BY Name';
        List<RecordType> rts = Database.query(
            'SELECT Id, Name, DeveloperName, IsActive, Description FROM RecordType WHERE SobjectType = :objName ORDER BY Name',
            AccessLevel.USER_MODE);
        a.columns.add(column('Name', 'Record type', 'text'));
        a.columns.add(column('DeveloperName', 'API name', 'text'));
        a.columns.add(column('IsActive', 'Active', 'boolean'));
        a.columns.add(column('Available', 'Available to you', 'boolean'));
        a.columns.add(column('IsDefault', 'Your default', 'boolean'));
        a.columns.add(column('Description', 'Description', 'text'));
        for (RecordType rt : rts) {
            Schema.RecordTypeInfo info = infos.get(rt.Id);
            a.rows.add(new Map<String, Object>{
                'Id' => rt.Id, 'Name' => rt.Name, 'DeveloperName' => rt.DeveloperName, 'IsActive' => rt.IsActive,
                'Available' => info != null && info.isAvailable(), 'IsDefault' => info != null && info.isDefaultRecordTypeMapping(),
                'Description' => rt.Description
            });
        }
        a.totalCount = a.rows.size();
    }

    static void listViews(DataAskService.Answer a, Topic t) {
        String obj = t.objectApiName;
        String soql = 'SELECT Id, Name, DeveloperName, SobjectType, LastModifiedDate FROM ListView'
            + (obj == null ? '' : ' WHERE SobjectType = \'' + String.escapeSingleQuotes(obj) + '\'') + ' ORDER BY SobjectType, Name';
        run(a, obj == null ? 'List views' : 'List views of ' + labelOf(obj), soql,
            new List<String>{ 'Name:List view:text', 'DeveloperName:API name:text', 'SobjectType:Object:text', 'LastModifiedDate:Last modified:datetime' });
    }

    static void org(DataAskService.Answer a) {
        Organization o = [SELECT Id, Name, OrganizationType, InstanceName, IsSandbox, CreatedDate FROM Organization LIMIT 1];
        a.title = 'Org details: ' + o.Name;
        a.soql = 'SELECT Name, OrganizationType, InstanceName, IsSandbox FROM Organization; OrgLimits.getMap()';
        a.columns.add(column('Item', 'Item', 'text'));
        a.columns.add(column('Value', 'Value', 'text'));
        a.columns.add(column('Max', 'Limit', 'number'));
        a.columns.add(column('Remaining', 'Remaining', 'number'));
        addRow(a, 'Org name', o.Name, null, null);
        addRow(a, 'Edition', o.OrganizationType, null, null);
        addRow(a, 'Instance', o.InstanceName, null, null);
        addRow(a, 'Sandbox', o.IsSandbox ? 'Yes' : 'No', null, null);
        addRow(a, 'Org Id', String.valueOf(o.Id), null, null);
        Map<String, System.OrgLimit> limits = OrgLimits.getMap();
        List<String> keys = new List<String>(limits.keySet());
        keys.sort();
        for (String k : keys) {
            System.OrgLimit l = limits.get(k);
            addRow(a, k, 'Used ' + l.getValue(), l.getLimit(), l.getLimit() - l.getValue());
        }
        a.totalCount = a.rows.size();
    }

    static void addRow(DataAskService.Answer a, String item, String value, Integer max, Integer remaining) {
        a.rows.add(new Map<String, Object>{ 'Id' => item, 'Item' => item, 'Value' => value, 'Max' => max, 'Remaining' => remaining });
    }

    static void sortRows(List<Map<String, Object>> rows, String key) {
        Map<String, List<Map<String, Object>>> byKey = new Map<String, List<Map<String, Object>>>();
        for (Map<String, Object> r : rows) {
            String k = String.valueOf(r.get(key)).toLowerCase();
            if (!byKey.containsKey(k)) byKey.put(k, new List<Map<String, Object>>());
            byKey.get(k).add(r);
        }
        List<String> keys = new List<String>(byKey.keySet());
        keys.sort();
        rows.clear();
        for (String k : keys) rows.addAll(byKey.get(k));
    }

    static AuraHandledException error(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}
