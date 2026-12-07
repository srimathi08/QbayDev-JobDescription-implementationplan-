/**
 * Candidate Matching tab - record workspaces (07-12-2026, CM-02).
 * Read side for the reusable cmRecordWorkspace LWC: lists of Account / Opportunity / Lead / Service__c /
 * Candidate_Communication__c records by their EXISTING record types, with search and named filters, plus the
 * Related / Activity / Chatter tabs of the detail drawer. Writes (create, inline edit, stage change) go through
 * Lightning Data Service in the LWC, so validation rules, triggers and field security apply as on the record page.
 * Everything runs in user mode (sharing, object and field access of the running user).
 */
public with sharing class CmWorkspaceController {

    static final Set<String> OBJECTS = new Set<String>{ 'Account', 'Opportunity', 'Lead', 'Service__c', 'Candidate_Communication__c' };
    // relationship columns the LWC may ask for (plain fields are checked against the describe)
    static final Set<String> PATHS = new Set<String>{
        'RecordType.Name', 'RecordType.DeveloperName', 'Owner.Name', 'Account.Name', 'CreatedBy.Name',
        'Account__r.Name', 'Opportunity__r.Name', 'Candidate_Account__r.Name', 'Job_Description__r.Name', 'ConvertedAccount.Name'
    };
    static final Map<String, List<String>> SEARCH_FIELDS = new Map<String, List<String>>{
        'Account' => new List<String>{ 'Name' },
        'Opportunity' => new List<String>{ 'Name', 'Account.Name' },
        'Lead' => new List<String>{ 'Name', 'Company', 'Email' },
        'Service__c' => new List<String>{ 'Name', 'Client_Name__c', 'emailfrom__c', 'whatsappfrom__c' },
        'Candidate_Communication__c' => new List<String>{ 'Name', 'Recipient__c' }
    };
    // named filters (no free SOQL from the client)
    static final Map<String, String> FILTERS = new Map<String, String>{
        'Opportunity:open' => 'IsClosed = false',
        'Opportunity:won' => 'IsWon = true',
        'Opportunity:hold' => 'Is_On_Hold__c = true',
        'Lead:open' => 'IsConverted = false',
        'Lead:converted' => 'IsConverted = true',
        'Lead:mine' => 'IsConverted = false AND OwnerId = :me'
    };

    public class RecordTypeRow {
        @AuraEnabled public Id id;
        @AuraEnabled public String devName;
        @AuraEnabled public String name;
        @AuraEnabled public Boolean available;
    }
    public class Row {
        @AuraEnabled public Id id;
        @AuraEnabled public String title;
        @AuraEnabled public String sub;
        @AuraEnabled public String status;
        @AuraEnabled public Datetime whenOn;
    }
    public class Section {
        @AuraEnabled public String key;
        @AuraEnabled public String title;
        @AuraEnabled public Integer total = 0;
        @AuraEnabled public List<Row> rows = new List<Row>();
    }
    public class Related {
        @AuraEnabled public List<Section> sections = new List<Section>();
        @AuraEnabled public List<Row> activity = new List<Row>();
        @AuraEnabled public List<Row> feed = new List<Row>();
        @AuraEnabled public Boolean canPost = false;
    }

    // ------------------------------------------------------------------ lists

    /**
     * Records of one object. recordTypes = DeveloperNames (empty = all); filter = a named filter above;
     * criteria = field -> exact value (picklists such as Status__c, Source_Channel__c); days = created in the last n days.
     */
    @AuraEnabled
    public static List<SObject> getRecords(String objectApiName, List<String> fields, List<String> recordTypes, String search,
            String filter, Map<String, String> criteria, Integer days, Integer limitSize) {
        if (!OBJECTS.contains(objectApiName)) throw aura('This list is not available here: ' + objectApiName);
        try {
            Map<String, Schema.SObjectField> fmap = Schema.getGlobalDescribe().get(objectApiName).getDescribe().fields.getMap();
            Set<String> cols = new Set<String>{ 'Id', 'Name' };
            for (String f : fields == null ? new List<String>() : fields) {
                if (String.isBlank(f)) continue;
                if (f.contains('.')) {
                    if (PATHS.contains(f)) cols.add(f);
                } else if (fmap.containsKey(f.toLowerCase()) && fmap.get(f.toLowerCase()).getDescribe().isAccessible()) {
                    cols.add(f);
                }
            }
            Map<String, Object> binds = new Map<String, Object>{ 'me' => UserInfo.getUserId() };
            List<String> conds = new List<String>();
            if (recordTypes != null && !recordTypes.isEmpty() && fmap.containsKey('recordtypeid')) {
                binds.put('rts', recordTypes);
                conds.add('RecordType.DeveloperName IN :rts');
            }
            if (String.isNotBlank(filter)) {
                String w = FILTERS.get(objectApiName + ':' + filter);
                if (w == null) throw aura('Unknown filter: ' + filter);
                conds.add(w);
            }
            Integer n = 0;
            if (criteria != null) {
                for (String f : criteria.keySet()) {
                    String v = criteria.get(f);
                    if (String.isBlank(v) || !fmap.containsKey(f.toLowerCase())) continue;
                    Schema.DescribeFieldResult fd = fmap.get(f.toLowerCase()).getDescribe();
                    if (!fd.isFilterable()) continue;
                    String key = 'c' + (n++);
                    binds.put(key, fd.getType() == Schema.DisplayType.BOOLEAN ? (Object) Boolean.valueOf(v) : (Object) v);
                    conds.add(fd.getName() + ' = :' + key);
                }
            }
            if (days != null && days > 0) {
                binds.put('since', System.now().addDays(-days));
                conds.add('CreatedDate >= :since');
            }
            if (String.isNotBlank(search)) {
                binds.put('term', '%' + search.trim() + '%');
                List<String> ors = new List<String>();
                for (String f : SEARCH_FIELDS.get(objectApiName)) ors.add(f + ' LIKE :term');
                conds.add('(' + String.join(ors, ' OR ') + ')');
            }
            Integer lim = limitSize == null || limitSize <= 0 ? 200 : Math.min(limitSize, 500);
            String soql = 'SELECT ' + String.join(new List<String>(cols), ', ') + ' FROM ' + objectApiName
                + (conds.isEmpty() ? '' : ' WHERE ' + String.join(conds, ' AND '))
                + ' ORDER BY ' + (objectApiName == 'Service__c' ? 'CreatedDate' : 'LastModifiedDate') + ' DESC LIMIT ' + lim;
            return Database.queryWithBinds(soql, binds, AccessLevel.USER_MODE);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw aura('Could not load the list: ' + e.getMessage());
        }
    }

    /** Active record types of the object, with whether the running user may create records of that type. */
    @AuraEnabled
    public static List<RecordTypeRow> getRecordTypes(String objectApiName) {
        if (!OBJECTS.contains(objectApiName)) throw aura('Not available here: ' + objectApiName);
        Map<Id, Schema.RecordTypeInfo> infos = Schema.getGlobalDescribe().get(objectApiName).getDescribe().getRecordTypeInfosById();
        List<RecordTypeRow> out = new List<RecordTypeRow>();
        for (RecordType rt : [
            SELECT Id, DeveloperName, Name FROM RecordType WHERE SobjectType = :objectApiName AND IsActive = true ORDER BY Name
        ]) {
            RecordTypeRow r = new RecordTypeRow();
            r.id = rt.Id;
            r.devName = rt.DeveloperName;
            r.name = rt.Name;
            r.available = infos.containsKey(rt.Id) && infos.get(rt.Id).isAvailable();
            out.add(r);
        }
        return out;
    }

    // ------------------------------------------------------------------ detail drawer

    @AuraEnabled
    public static Related getRelated(Id recordId) {
        if (recordId == null) throw aura('No record.');
        try {
            String type = String.valueOf(recordId.getSObjectType());
            Related r = new Related();
            if (type == 'Account') {
                Section c = section('contacts', 'Contacts');
                for (Contact x : [SELECT Id, Name, Title, Email FROM Contact WHERE AccountId = :recordId WITH USER_MODE ORDER BY Name LIMIT 10]) {
                    c.rows.add(row(x.Id, x.Name, join(x.Title, x.Email), null, null));
                }
                Section o = section('opps', 'Opportunities');
                for (Opportunity x : [
                    SELECT Id, Name, StageName, CloseDate, RecordType.Name FROM Opportunity WHERE AccountId = :recordId WITH USER_MODE
                    ORDER BY CloseDate DESC LIMIT 10
                ]) {
                    o.rows.add(row(x.Id, x.Name, join(x.RecordType?.Name, x.CloseDate == null ? null : 'closes ' + x.CloseDate.format()), x.StageName, null));
                }
                Section p = section('presented', 'Presented to clients');
                for (Presented_Candidate__c x : [
                    SELECT Id, Opportunity__r.Name, Status__c, CreatedDate FROM Presented_Candidate__c WHERE Candidate_Name__c = :recordId WITH USER_MODE
                    ORDER BY CreatedDate DESC LIMIT 10
                ]) {
                    p.rows.add(row(x.Id, x.Opportunity__r?.Name, null, x.Status__c, x.CreatedDate));
                }
                addIfAny(r, new List<Section>{ c, o, p });
            } else if (type == 'Opportunity') {
                Section c = section('roles', 'Client contacts');
                for (OpportunityContactRole x : [
                    SELECT ContactId, Contact.Name, Role, IsPrimary FROM OpportunityContactRole WHERE OpportunityId = :recordId WITH USER_MODE LIMIT 10
                ]) {
                    c.rows.add(row(x.ContactId, x.Contact.Name, join(x.Role, x.IsPrimary ? 'primary' : null), null, null));
                }
                Section p = section('presented', 'Presented candidates');
                for (Presented_Candidate__c x : [
                    SELECT Id, Candidate_Name__r.Name, Status__c, CreatedDate FROM Presented_Candidate__c WHERE Opportunity__c = :recordId WITH USER_MODE
                    ORDER BY CreatedDate DESC LIMIT 10
                ]) {
                    p.rows.add(row(x.Id, x.Candidate_Name__r?.Name, null, x.Status__c, x.CreatedDate));
                }
                Section i = section('interviews', 'Interviews');
                for (Interview__c x : [
                    SELECT Id, Candidate_Name__r.Name, Interview_Round__c, Scheduled_Date_Time__c FROM Interview__c WHERE Opportunity__c = :recordId WITH USER_MODE
                    ORDER BY Scheduled_Date_Time__c DESC NULLS LAST LIMIT 10
                ]) {
                    i.rows.add(row(x.Id, x.Candidate_Name__r?.Name, x.Interview_Round__c, null, x.Scheduled_Date_Time__c));
                }
                addIfAny(r, new List<Section>{ c, p, i });
            }
            Boolean isWho = type == 'Lead' || type == 'Contact';
            String taskWhere = isWho ? 'WhoId = :recordId' : 'WhatId = :recordId';
            Map<String, Object> binds = new Map<String, Object>{ 'recordId' => recordId };
            for (SObject s : Database.queryWithBinds(
                'SELECT Id, Subject, Status, ActivityDate, CreatedDate, Owner.Name, TaskSubtype FROM Task WHERE ' + taskWhere
                    + ' ORDER BY CreatedDate DESC LIMIT 20', binds, AccessLevel.USER_MODE)) {
                Task t = (Task) s;
                r.activity.add(row(t.Id, t.Subject, join(t.TaskSubtype == 'Call' ? 'Call' : 'Task', t.Owner?.Name), t.Status,
                    t.ActivityDate != null ? Datetime.newInstance(t.ActivityDate, Time.newInstance(0, 0, 0, 0)) : t.CreatedDate));
            }
            for (SObject s : Database.queryWithBinds(
                'SELECT Id, Subject, StartDateTime, Owner.Name FROM Event WHERE ' + taskWhere + ' ORDER BY StartDateTime DESC LIMIT 10',
                binds, AccessLevel.USER_MODE)) {
                Event e = (Event) s;
                r.activity.add(row(e.Id, e.Subject, join('Event', e.Owner?.Name), null, e.StartDateTime));
            }
            r.canPost = type == 'Account' || type == 'Opportunity';
            if (r.canPost) {
                try {
                    for (FeedItem f : [
                        SELECT Id, Body, Title, CreatedDate, CreatedBy.Name FROM FeedItem WHERE ParentId = :recordId ORDER BY CreatedDate DESC LIMIT 20
                    ]) {
                        String body = f.Body == null ? f.Title : f.Body.stripHtmlTags();
                        if (String.isBlank(body)) continue;
                        r.feed.add(row(f.Id, f.CreatedBy?.Name, body.abbreviate(500), null, f.CreatedDate));
                    }
                } catch (Exception e) {
                    r.canPost = false; // Chatter is off for this object
                }
            }
            return r;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw aura('Could not load the related records: ' + e.getMessage());
        }
    }

    /** Chatter post on an Account or Opportunity, with an optional @mention (same path as Match Center). */
    @AuraEnabled
    public static void postFeed(Id parentId, String text, Id mentionUserId) {
        if (parentId == null) throw aura('Choose a record first.');
        String type = String.valueOf(parentId.getSObjectType());
        if (type != 'Account' && type != 'Opportunity') throw aura('Posts go on accounts and opportunities only.');
        MatchCenterController.postToFeed(parentId, text, mentionUserId);
    }

    // ------------------------------------------------------------------ helpers

    static Section section(String key, String title) {
        Section s = new Section();
        s.key = key;
        s.title = title;
        return s;
    }
    static void addIfAny(Related r, List<Section> items) {
        for (Section s : items) {
            s.total = s.rows.size();
            r.sections.add(s);
        }
    }
    static Row row(Id id, String title, String sub, String status, Datetime whenOn) {
        Row r = new Row();
        r.id = id;
        r.title = title;
        r.sub = sub;
        r.status = status;
        r.whenOn = whenOn;
        return r;
    }
    static String join(String a, String b) {
        List<String> parts = new List<String>();
        if (String.isNotBlank(a)) parts.add(a);
        if (String.isNotBlank(b)) parts.add(b);
        return String.join(parts, ' · ');
    }
    static AuraHandledException aura(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}
