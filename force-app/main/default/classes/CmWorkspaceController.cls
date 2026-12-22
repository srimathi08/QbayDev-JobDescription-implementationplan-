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
        'Candidate_Communication__c' => new List<String>{ 'Name', 'Recipient__c', 'Subject__c', 'Candidate_Account__r.Name' }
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
        // CM-R4: newest 10 emails (EmailMessage) on the record
        @AuraEnabled public List<Row> emails = new List<Row>();
        @AuraEnabled public Boolean canPost = false;
    }

    // ------------------------------------------------------------------ lists

    /**
     * 11-12-2026: record counts for the tabs of a list (same record types / filter / criteria as getRecords), one
     * COUNT() per tab. tabs: tab key -> 'RT1,RT2|filter' (both parts optional). Returns tab key -> count.
     */
    @AuraEnabled
    public static Map<String, Integer> countTabs(String objectApiName, Map<String, String> tabs, Map<String, String> criteria) {
        if (!OBJECTS.contains(objectApiName)) throw aura('This list is not available here: ' + objectApiName);
        Map<String, Integer> out = new Map<String, Integer>();
        if (tabs == null) return out;
        try {
            Map<String, Schema.SObjectField> fmap = Schema.getGlobalDescribe().get(objectApiName).getDescribe().fields.getMap();
            Integer i = 0;
            for (String key : tabs.keySet()) {
                if (i++ >= 12) break;
                String spec = tabs.get(key) == null ? '' : tabs.get(key);
                String rtPart = spec.substringBefore('|');
                String filter = spec.contains('|') ? spec.substringAfter('|') : null;
                List<String> rts = new List<String>();
                for (String r : rtPart.split(',')) {
                    if (String.isNotBlank(r)) rts.add(r.trim());
                }
                Map<String, Object> binds = new Map<String, Object>{ 'me' => UserInfo.getUserId() };
                List<String> conds = new List<String>();
                if (!rts.isEmpty() && fmap.containsKey('recordtypeid')) {
                    binds.put('rts', rts);
                    conds.add('RecordType.DeveloperName IN :rts');
                }
                if (String.isNotBlank(filter)) {
                    String w = FILTERS.get(objectApiName + ':' + filter);
                    if (w == null) continue;
                    conds.add(w);
                }
                Integer n = 0;
                if (criteria != null) {
                    for (String f : criteria.keySet()) {
                        String v = criteria.get(f);
                        if (String.isBlank(v) || !fmap.containsKey(f.toLowerCase())) continue;
                        Schema.DescribeFieldResult fd = fmap.get(f.toLowerCase()).getDescribe();
                        if (!fd.isFilterable() || !fd.isAccessible()) continue;
                        String bk = 'c' + (n++);
                        binds.put(bk, fd.getType() == Schema.DisplayType.BOOLEAN ? (Object) Boolean.valueOf(v) : (Object) v);
                        conds.add(fd.getName() + ' = :' + bk);
                    }
                }
                String soql = 'SELECT COUNT() FROM ' + objectApiName + (conds.isEmpty() ? '' : ' WHERE ' + String.join(conds, ' AND '));
                out.put(key, Database.countQueryWithBinds(soql, binds, AccessLevel.USER_MODE));
            }
            return out;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmWorkspaceController', 'countTabs');
            throw aura(CmErrors.friendly('Could not count the list', e));
        }
    }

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
                    if (PATHS.contains(f) && canRead(fmap, f)) cols.add(f);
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
                    if (!fd.isFilterable() || !fd.isAccessible()) continue;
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
                for (String f : SEARCH_FIELDS.get(objectApiName)) {
                    if (canRead(fmap, f)) ors.add(f + ' LIKE :term');
                }
                conds.add('(' + String.join(ors, ' OR ') + ')');
            }
            Integer lim = limitSize == null || limitSize <= 0 ? 200 : Math.min(limitSize, 500);
            String soql = 'SELECT ' + String.join(new List<String>(cols), ', ') + ' FROM ' + objectApiName
                + (conds.isEmpty() ? '' : ' WHERE ' + String.join(conds, ' AND '))
                + ' ORDER BY ' + (objectApiName == 'Service__c' || objectApiName == 'Candidate_Communication__c' ? 'CreatedDate' : 'LastModifiedDate') + ' DESC LIMIT ' + lim;
            return Database.queryWithBinds(soql, binds, AccessLevel.USER_MODE);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmWorkspaceController', 'getRecords');
            throw aura(CmErrors.friendly('Could not load the list', e));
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
                r.activity.add(row(t.Id, t.Subject, join(t.TaskSubtype == 'Call' ? 'Call' : t.TaskSubtype == 'Email' ? 'Email' : 'Task', t.Owner?.Name), t.Status,
                    t.ActivityDate != null ? Datetime.newInstance(t.ActivityDate, Time.newInstance(0, 0, 0, 0)) : t.CreatedDate));
            }
            for (SObject s : Database.queryWithBinds(
                'SELECT Id, Subject, StartDateTime, Owner.Name FROM Event WHERE ' + taskWhere + ' ORDER BY StartDateTime DESC LIMIT 10',
                binds, AccessLevel.USER_MODE)) {
                Event e = (Event) s;
                r.activity.add(row(e.Id, e.Subject, join('Event', e.Owner?.Name), null, e.StartDateTime));
            }
            r.emails = emailsFor(recordId, type);
            r.canPost = FEED_TYPES.contains(type);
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
            UtilityClass.createElog(e, 'CmWorkspaceController', 'getRelated');
            throw aura(CmErrors.friendly('Could not load the related records', e));
        }
    }

    /** CM-R4: objects with Chatter feed tracking on in QbayDev (Lead checked 14-12-2026) */
    static final Set<String> FEED_TYPES = new Set<String>{ 'Account', 'Opportunity', 'Lead' };

    /**
     * CM-R4: the newest 10 emails of a record, in user mode. Account and Opportunity: EmailMessage.RelatedToId;
     * Lead: EmailMessageRelation (RelationId = the Lead). An org or user without email access gets an empty list.
     */
    @TestVisible
    static List<Row> emailsFor(Id recordId, String type) {
        List<Row> out = new List<Row>();
        try {
            List<EmailMessage> mails;
            if (type == 'Lead') {
                Set<Id> ids = new Set<Id>();
                for (EmailMessageRelation x : [
                    SELECT EmailMessageId FROM EmailMessageRelation WHERE RelationId = :recordId WITH USER_MODE LIMIT 200
                ]) {
                    ids.add(x.EmailMessageId);
                }
                mails = [
                    SELECT Id, Subject, ToAddress, MessageDate, CreatedDate, Incoming FROM EmailMessage WHERE Id IN :ids WITH USER_MODE
                    ORDER BY MessageDate DESC NULLS LAST LIMIT 10
                ];
            } else if (type == 'Account' || type == 'Opportunity') {
                mails = [
                    SELECT Id, Subject, ToAddress, MessageDate, CreatedDate, Incoming FROM EmailMessage WHERE RelatedToId = :recordId WITH USER_MODE
                    ORDER BY MessageDate DESC NULLS LAST LIMIT 10
                ];
            } else {
                return out;
            }
            for (EmailMessage m : mails) {
                out.add(row(m.Id, String.isBlank(m.Subject) ? '(no subject)' : m.Subject,
                    join(m.Incoming ? 'Incoming' : 'Outgoing', String.isBlank(m.ToAddress) ? null : 'to ' + m.ToAddress),
                    null, m.MessageDate != null ? m.MessageDate : m.CreatedDate));
            }
        } catch (Exception e) {
            out.clear(); // no access to email records: the drawer simply shows none
        }
        return out;
    }

    /** Chatter post on an Account, Opportunity or Lead (CM-R4), with an optional @mention (same path as Match Center). */
    @AuraEnabled
    public static void postFeed(Id parentId, String text, Id mentionUserId) {
        if (parentId == null) throw aura('Choose a record first.');
        String type = String.valueOf(parentId.getSObjectType());
        if (!FEED_TYPES.contains(type)) throw aura('Posts go on accounts, opportunities and leads only.');
        MatchCenterController.postToFeed(parentId, text, mentionUserId);
    }

    /**
     * 22-12-2026 (QA CM-CHT-006): post with a file the user uploaded (ContentDocument). The file is shared with
     * the record through the post. Without a file this is postFeed.
     */
    @AuraEnabled
    public static void postFeedWithFile(Id parentId, String text, Id mentionUserId, Id contentDocumentId) {
        if (contentDocumentId == null) { postFeed(parentId, text, mentionUserId); return; }
        if (parentId == null) throw aura('Choose a record first.');
        String type = String.valueOf(parentId.getSObjectType());
        if (!FEED_TYPES.contains(type)) throw aura('Posts go on accounts, opportunities and leads only.');
        List<ContentVersion> vs = [SELECT Id FROM ContentVersion WHERE ContentDocumentId = :contentDocumentId AND IsLatest = true LIMIT 1];
        if (vs.isEmpty()) throw aura('The file was not found. Please attach it again.');
        String body = String.isBlank(text) ? '' : text.trim().left(10000);
        try {
            if (mentionUserId == null || Test.isRunningTest()) {
                insert new FeedItem(ParentId = parentId, Body = String.isBlank(body) ? null : body, Type = 'ContentPost', RelatedRecordId = vs[0].Id);
                return;
            }
            ConnectApi.FeedItemInput input = new ConnectApi.FeedItemInput();
            input.subjectId = parentId;
            input.feedElementType = ConnectApi.FeedElementType.FeedItem;
            input.body = new ConnectApi.MessageBodyInput();
            input.body.messageSegments = new List<ConnectApi.MessageSegmentInput>();
            ConnectApi.MentionSegmentInput mention = new ConnectApi.MentionSegmentInput();
            mention.id = mentionUserId;
            input.body.messageSegments.add(mention);
            ConnectApi.TextSegmentInput t = new ConnectApi.TextSegmentInput();
            t.text = ' ' + body;
            input.body.messageSegments.add(t);
            input.capabilities = new ConnectApi.FeedElementCapabilitiesInput();
            input.capabilities.files = new ConnectApi.FilesCapabilityInput();
            input.capabilities.files.items = new List<ConnectApi.FileIdInput>();
            ConnectApi.FileIdInput f = new ConnectApi.FileIdInput();
            f.id = contentDocumentId;
            input.capabilities.files.items.add(f);
            ConnectApi.ChatterFeeds.postFeedElement(Network.getNetworkId(), input);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmWorkspaceController', 'postFeedWithFile');
            throw aura(CmErrors.friendly('Could not post', e));
        }
    }

    /** 22-12-2026 (QA CM-CHT-005): comment on a team feed post. */
    @AuraEnabled
    public static void addFeedComment(Id feedItemId, String text) {
        if (feedItemId == null) throw aura('Choose a post first.');
        if (String.isBlank(text)) throw aura('Write a comment first.');
        try {
            insert new FeedComment(FeedItemId = feedItemId, CommentBody = text.trim().left(10000), CommentType = 'TextComment');
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmWorkspaceController', 'addFeedComment');
            throw aura(CmErrors.friendly('Could not add the comment', e));
        }
    }

    // ------------------------------------------------------------------ Engage (CM-04)

    public class ActivityRow {
        @AuraEnabled public Id id;
        @AuraEnabled public String kind;      // task | call | event
        @AuraEnabled public String subject;
        @AuraEnabled public String status;
        @AuraEnabled public String priority;
        @AuraEnabled public Id whoId;
        @AuraEnabled public String whoName;
        @AuraEnabled public Id whatId;
        @AuraEnabled public String whatName;
        @AuraEnabled public Date dueOn;
        @AuraEnabled public Datetime startOn;
        @AuraEnabled public Boolean overdue = false;
    }

    /**
     * The running user's work, like My Tasks: view = mine (open tasks + events in the next 14 days),
     * overdue (open tasks due before today) or week (open tasks due and events this week).
     */
    @AuraEnabled
    public static List<ActivityRow> getActivities(String view) {
        String v = String.isBlank(view) ? 'mine' : view;
        if (!new Set<String>{ 'mine', 'overdue', 'week' }.contains(v)) throw aura('Unknown view: ' + view);
        try {
            Id me = UserInfo.getUserId();
            Date today = Date.today();
            List<ActivityRow> out = new List<ActivityRow>();
            List<Task> tasks;
            if (v == 'overdue') {
                tasks = [
                    SELECT Id, Subject, Status, Priority, ActivityDate, TaskSubtype, WhoId, Who.Name, WhatId, What.Name FROM Task
                    WHERE OwnerId = :me AND IsClosed = false AND ActivityDate < :today WITH USER_MODE ORDER BY ActivityDate ASC LIMIT 200
                ];
            } else if (v == 'week') {
                tasks = [
                    SELECT Id, Subject, Status, Priority, ActivityDate, TaskSubtype, WhoId, Who.Name, WhatId, What.Name FROM Task
                    WHERE OwnerId = :me AND IsClosed = false AND ActivityDate = THIS_WEEK WITH USER_MODE ORDER BY ActivityDate ASC LIMIT 200
                ];
            } else {
                tasks = [
                    SELECT Id, Subject, Status, Priority, ActivityDate, TaskSubtype, WhoId, Who.Name, WhatId, What.Name FROM Task
                    WHERE OwnerId = :me AND IsClosed = false WITH USER_MODE ORDER BY ActivityDate ASC NULLS LAST LIMIT 200
                ];
            }
            for (Task t : tasks) {
                ActivityRow r = new ActivityRow();
                r.id = t.Id;
                r.kind = t.TaskSubtype == 'Call' ? 'call' : 'task';
                r.subject = t.Subject;
                r.status = t.Status;
                r.priority = t.Priority;
                r.whoId = t.WhoId;
                r.whoName = t.Who?.Name;
                r.whatId = t.WhatId;
                r.whatName = t.What?.Name;
                r.dueOn = t.ActivityDate;
                r.overdue = t.ActivityDate != null && t.ActivityDate < today;
                out.add(r);
            }
            if (v != 'overdue') {
                List<Event> events;
                if (v == 'week') {
                    events = [
                        SELECT Id, Subject, StartDateTime, WhoId, Who.Name, WhatId, What.Name FROM Event
                        WHERE OwnerId = :me AND StartDateTime = THIS_WEEK WITH USER_MODE ORDER BY StartDateTime ASC LIMIT 100
                    ];
                } else {
                    Datetime fromOn = Datetime.newInstance(today, Time.newInstance(0, 0, 0, 0));
                    Datetime toOn = fromOn.addDays(15);
                    events = [
                        SELECT Id, Subject, StartDateTime, WhoId, Who.Name, WhatId, What.Name FROM Event
                        WHERE OwnerId = :me AND StartDateTime >= :fromOn AND StartDateTime < :toOn WITH USER_MODE ORDER BY StartDateTime ASC LIMIT 100
                    ];
                }
                for (Event e : events) {
                    ActivityRow r = new ActivityRow();
                    r.id = e.Id;
                    r.kind = 'event';
                    r.subject = e.Subject;
                    r.whoId = e.WhoId;
                    r.whoName = e.Who?.Name;
                    r.whatId = e.WhatId;
                    r.whatName = e.What?.Name;
                    r.startOn = e.StartDateTime;
                    r.dueOn = e.StartDateTime?.date();
                    out.add(r);
                }
            }
            return out;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmWorkspaceController', 'getActivities');
            throw aura(CmErrors.friendly('Could not load your tasks', e));
        }
    }

    /** Marks one of the user's tasks done with the org's default closed status. */
    @AuraEnabled
    public static void completeTask(Id taskId) {
        if (taskId == null || taskId.getSObjectType() != Task.SObjectType) throw aura('Choose a task.');
        try {
            List<TaskStatus> closed = [SELECT MasterLabel FROM TaskStatus WHERE IsClosed = true ORDER BY SortOrder LIMIT 1];
            String status = closed.isEmpty() ? 'Completed' : closed[0].MasterLabel;
            Database.update(new Task(Id = taskId, Status = status), AccessLevel.USER_MODE);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmWorkspaceController', 'completeTask');
            throw aura(CmErrors.friendly('Could not complete the task', e));
        }
    }

    public class FeedRow {
        @AuraEnabled public Id id;
        @AuraEnabled public Id parentId;
        @AuraEnabled public String parentName;
        @AuraEnabled public String parentType;
        @AuraEnabled public String who;
        @AuraEnabled public String text;
        @AuraEnabled public Datetime whenOn;
        @AuraEnabled public Integer comments;
        // 22-12-2026 (QA CM-CHT-005 / CM-CHT-006): comments under the post and the attached file
        @AuraEnabled public List<CommentRow> commentList;
        @AuraEnabled public Id fileId;        // ContentDocumentId
        @AuraEnabled public String fileName;
    }

    public class CommentRow {
        @AuraEnabled public Id id;
        @AuraEnabled public String who;
        @AuraEnabled public String text;
        @AuraEnabled public Datetime whenOn;
    }

    /**
     * Team feed: Chatter posts on accounts and opportunities only (one record when parentId is given,
     * else the most recently worked accounts and opportunities).
     */
    @AuraEnabled
    public static List<FeedRow> getTeamFeed(Id parentId, Integer limitSize) {
        Integer lim = limitSize == null || limitSize <= 0 ? 50 : Math.min(limitSize, 200);
        Set<Id> parents = new Set<Id>();
        if (parentId != null) {
            String type = String.valueOf(parentId.getSObjectType());
            if (type != 'Account' && type != 'Opportunity') throw aura('The team feed covers accounts and opportunities only.');
            parents.add(parentId);
        } else {
            parents.addAll(new Map<Id, Opportunity>([SELECT Id FROM Opportunity WITH USER_MODE ORDER BY LastModifiedDate DESC LIMIT 300]).keySet());
            parents.addAll(new Map<Id, Account>([SELECT Id FROM Account WITH USER_MODE ORDER BY LastModifiedDate DESC LIMIT 300]).keySet());
        }
        List<FeedRow> out = new List<FeedRow>();
        Set<Id> versionIds = new Set<Id>();
        Map<Id, FeedRow> rowByVersion = new Map<Id, FeedRow>();
        try {
            for (FeedItem f : [
                SELECT Id, Body, Title, Type, RelatedRecordId, CreatedDate, CreatedBy.Name, ParentId, Parent.Name, CommentCount,
                    (SELECT Id, CommentBody, CreatedDate, CreatedBy.Name FROM FeedComments ORDER BY CreatedDate ASC LIMIT 20)
                FROM FeedItem WHERE ParentId IN :parents ORDER BY CreatedDate DESC LIMIT :lim
            ]) {
                String body = f.Body == null ? '' : f.Body.stripHtmlTags();
                Boolean hasFile = f.Type == 'ContentPost' && f.RelatedRecordId != null;
                if (String.isBlank(body) && !hasFile) body = f.Title;
                if (String.isBlank(body) && !hasFile) continue;
                FeedRow r = new FeedRow();
                r.id = f.Id;
                r.parentId = f.ParentId;
                r.parentName = f.Parent?.Name;
                r.parentType = String.valueOf(f.ParentId.getSObjectType()) == 'Account' ? 'Account' : 'Opportunity';
                r.who = f.CreatedBy?.Name;
                r.text = body.abbreviate(1000);
                r.whenOn = f.CreatedDate;
                r.comments = f.CommentCount;
                r.commentList = new List<CommentRow>();
                for (FeedComment c : f.FeedComments) {
                    CommentRow cr = new CommentRow();
                    cr.id = c.Id;
                    cr.who = c.CreatedBy?.Name;
                    cr.text = c.CommentBody == null ? '' : c.CommentBody.stripHtmlTags().abbreviate(1000);
                    cr.whenOn = c.CreatedDate;
                    r.commentList.add(cr);
                }
                if (hasFile) { versionIds.add(f.RelatedRecordId); rowByVersion.put(f.RelatedRecordId, r); }
                out.add(r);
            }
            if (!versionIds.isEmpty()) {
                for (ContentVersion v : [SELECT Id, ContentDocumentId, Title, FileExtension FROM ContentVersion WHERE Id IN :versionIds]) {
                    FeedRow r = rowByVersion.get(v.Id);
                    if (r == null) continue;
                    r.fileId = v.ContentDocumentId;
                    r.fileName = v.Title + (String.isBlank(v.FileExtension) || v.Title.endsWithIgnoreCase('.' + v.FileExtension) ? '' : '.' + v.FileExtension);
                }
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmWorkspaceController', 'getTeamFeed');
            throw aura(CmErrors.friendly('Could not load the team feed', e));
        }
        return out;
    }

    // ------------------------------------------------------------------ helpers

    /** Field readable by the running user; for a path (Account.Name, X__r.Name) the lookup field is checked. */
    static Boolean canRead(Map<String, Schema.SObjectField> fmap, String path) {
        String f = path.contains('.') ? path.substringBefore('.') : path;
        if (path.contains('.')) f = f.endsWith('__r') ? f.removeEnd('__r') + '__c' : f + 'Id';
        Schema.SObjectField sf = fmap.get(f.toLowerCase());
        return sf != null && sf.getDescribe().isAccessible();
    }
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
    // ------------------------------------------------------------------ CM-NAV (15-12-2026)

    /** Where a record opens inside Candidate Matching (see recordKind). */
    public class RecordKind {
        @AuraEnabled public String kind;          // candidate, client, job, opportunity, lead, record
        @AuraEnabled public Id recordId;
        @AuraEnabled public String objectApiName;
        @AuraEnabled public String name;
        @AuraEnabled public Id jobId;             // the job (Resourcing Opportunity) to open, when there is one
        @AuraEnabled public String jobName;
        @AuraEnabled public String note;          // shown when the record has no screen of its own here
    }

    /**
     * CM-NAV: what kind of record an Id is, so a link inside Candidate Matching opens Candidate 360, Job 360 or the
     * record's details panel instead of the standard record page. Candidate = Account of record type Candidates;
     * job = Opportunity of record type Resourcing; a JD or SOW opens the job it belongs to; a Contact opens itself.
     */
    @AuraEnabled
    public static RecordKind recordKind(Id recordId) {
        if (recordId == null) throw aura('No record was given to open.');
        RecordKind k = new RecordKind();
        k.recordId = recordId;
        Schema.SObjectType t = recordId.getSObjectType();
        k.objectApiName = t.getDescribe().getName();
        k.kind = 'record';
        try {
            if (t == Account.SObjectType) {
                List<Account> a = [SELECT Name, RecordType.DeveloperName FROM Account WHERE Id = :recordId WITH USER_MODE LIMIT 1];
                if (a.isEmpty()) throw notFound();
                k.name = a[0].Name;
                k.kind = a[0].RecordType.DeveloperName == 'Candidates' ? 'candidate' : 'client';
            } else if (t == Opportunity.SObjectType) {
                List<Opportunity> o = [SELECT Name, RecordType.DeveloperName FROM Opportunity WHERE Id = :recordId WITH USER_MODE LIMIT 1];
                if (o.isEmpty()) throw notFound();
                k.name = o[0].Name;
                if (o[0].RecordType.DeveloperName == 'Resourcing') {
                    k.kind = 'job';
                    k.jobId = recordId;
                    k.jobName = o[0].Name;
                } else {
                    k.kind = 'opportunity';
                }
            } else if (t == Lead.SObjectType) {
                List<Lead> l = [SELECT Name FROM Lead WHERE Id = :recordId WITH USER_MODE LIMIT 1];
                if (l.isEmpty()) throw notFound();
                k.name = l[0].Name;
                k.kind = 'lead';
            } else if (t == Job_Description__c.SObjectType) {
                List<Job_Description__c> j = [SELECT Name, Opportunity__c, Opportunity__r.Name FROM Job_Description__c WHERE Id = :recordId WITH USER_MODE LIMIT 1];
                if (j.isEmpty()) throw notFound();
                k.name = j[0].Name;
                Id jobId = j[0].Opportunity__c;
                String jobName = j[0].Opportunity__r?.Name;
                if (jobId == null) {
                    List<Opportunity> o = [SELECT Id, Name FROM Opportunity WHERE JD_Lookup__c = :recordId WITH USER_MODE ORDER BY CreatedDate DESC LIMIT 1];
                    if (!o.isEmpty()) {
                        jobId = o[0].Id;
                        jobName = o[0].Name;
                    }
                }
                setJob(k, jobId, jobName, 'This job description is not linked to a job yet. Its details are shown here.');
            } else if (t == SOW__c.SObjectType) {
                List<SOW__c> w = [SELECT Name, Opportunity_Name__c, Opportunity_Name__r.Name FROM SOW__c WHERE Id = :recordId WITH USER_MODE LIMIT 1];
                if (w.isEmpty()) throw notFound();
                k.name = w[0].Name;
                setJob(k, w[0].Opportunity_Name__c, w[0].Opportunity_Name__r?.Name, 'This SOW is not linked to a job. Its details are shown here.');
            } else {
                List<SObject> r = Database.query('SELECT Id FROM ' + k.objectApiName + ' WHERE Id = :recordId WITH USER_MODE LIMIT 1');
                if (r.isEmpty()) throw notFound();
            }
        } catch (QueryException e) {
            throw aura('You don\'t have access to this record. Ask your admin if you need it.');
        }
        return k;
    }
    static void setJob(RecordKind k, Id jobId, String jobName, String noJobNote) {
        if (jobId != null) {
            k.kind = 'job';
            k.jobId = jobId;
            k.jobName = jobName;
        } else {
            k.note = noJobNote;
        }
    }
    static AuraHandledException notFound() {
        return aura('This record was deleted, or you don\'t have access to it.');
    }

    static AuraHandledException aura(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}