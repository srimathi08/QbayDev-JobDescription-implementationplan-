/**
 * Qbay Home upload (30-11-2026): a password-protected PDF is stopped at upload with a clear message.
 * Processing-time handling of locked files is covered by IntakeFileCheckTest.
 */
@IsTest
private class IntakeUploadLockTest {

    static final String LOCKED_PDF = '%PDF-1.7\n1 0 obj << /Type /Catalog >> endobj\ntrailer << /Root 1 0 R /Encrypt 5 0 R /ID [<a1><b2>] >>\n%%EOF';
    static final String PLAIN_PDF = '%PDF-1.7\n1 0 obj << /Type /Catalog >> endobj\nBT (Skills: Encryption, AES) Tj ET\ntrailer << /Root 1 0 R >>\n%%EOF';

    static ContentVersion upload(String name, String body) {
        ContentVersion cv = new ContentVersion(Title = name.substringBeforeLast('.'), PathOnClient = name, VersionData = Blob.valueOf(body));
        insert cv;
        return [SELECT Id, ContentDocumentId, FileExtension, ContentSize FROM ContentVersion WHERE Id = :cv.Id];
    }

    @IsTest
    static void uploadListMarksLockedPdf() {
        ContentVersion locked = upload('Resume_Locked.pdf', LOCKED_PDF);
        ContentVersion plain = upload('Resume_Plain.pdf', PLAIN_PDF);
        Test.startTest();
        List<IntakeController.UploadedFile> files = IntakeController.getUploadedFileDetails(
            new List<Id>{ locked.ContentDocumentId, plain.ContentDocumentId });
        Test.stopTest();
        System.assertEquals(2, files.size());
        System.assertEquals(IntakeController.LOCKED_PROBLEM, files[0].problem);
        System.assert(files[0].pendingMessage.contains('"Resume_Locked.pdf" is password-protected'), files[0].pendingMessage);
        System.assert(files[0].pendingMessage.contains('upload it again'), files[0].pendingMessage);
        System.assertEquals(null, files[1].problem, 'a normal PDF (even one mentioning encryption) is ready');
    }

    @IsTest
    static void lockedUploadIsRejectedBeforeProcessing() {
        ContentVersion locked = upload('Resume_Locked.pdf', LOCKED_PDF);
        Test.startTest();
        List<IntakeController.IntakeStatus> rows = IntakeController.submitUploadedFilesWithClient(
            new List<Id>{ locked.ContentDocumentId }, new List<String>{ IntakeController.TYPE_RESUME }, 'lock-test-1', null);
        Test.stopTest();
        System.assertEquals(1, rows.size());
        System.assertEquals('Rejected', rows[0].status);
        System.assert(rows[0].message.contains(IntakeFileCheck.LOCKED_MARKER), rows[0].message);
        System.assertEquals(0, [SELECT COUNT() FROM Service__c WHERE Status__c = 'Queued'], 'nothing queued for the AI');
    }

    @IsTest
    static void onlySmallPdfsAreReadAtUpload() {
        ContentVersion locked = upload('Resume_Locked.pdf', LOCKED_PDF);
        System.assert(IntakeController.isLockedUpload(locked));
        ContentVersion big = (ContentVersion) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'Id' => locked.Id, 'FileExtension' => 'pdf', 'ContentSize' => IntakeController.MAX_LOCK_CHECK_BYTES + 1 }), ContentVersion.class);
        System.assert(!IntakeController.isLockedUpload(big), 'large files are left to the processing check');
        ContentVersion word = (ContentVersion) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'Id' => locked.Id, 'FileExtension' => 'docx', 'ContentSize' => locked.ContentSize }), ContentVersion.class);
        System.assert(!IntakeController.isLockedUpload(word), 'only PDFs are read');
        System.assert(!IntakeController.isLockedUpload(null));
    }
}
