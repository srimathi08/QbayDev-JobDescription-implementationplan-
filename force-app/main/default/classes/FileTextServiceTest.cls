@isTest
private class FileTextServiceTest {

    private static Blob docx(String bodyXml) {
        Compression.ZipWriter w = new Compression.ZipWriter();
        w.addEntry('word/document.xml', Blob.valueOf('<?xml version="1.0"?><w:document xmlns:w="x"><w:body>'
            + bodyXml + '</w:body></w:document>'));
        return w.getArchive();
    }

    private static Id fileOn(Id recordId, String title, String pathOnClient, Blob data) {
        ContentVersion cv = new ContentVersion(Title = title, PathOnClient = pathOnClient, VersionData = data,
            FirstPublishLocationId = recordId);
        insert cv;
        return cv.Id;
    }

    private static ContentVersion version(Id versionId) {
        return [SELECT Id, ContentDocumentId, Title, FileExtension, ContentSize FROM ContentVersion WHERE Id = :versionId];
    }

    // ---------------- same results as the classes it copies ----------------

    @isTest
    static void wordTextIsTheSameAsDocxText() {
        List<Blob> samples = new List<Blob>{
            docx('<w:p><w:r><w:t>Karthik Iyer</w:t></w:r></w:p><w:p><w:r><w:t>Skills: Apex</w:t><w:tab/><w:t>LWC</w:t></w:r></w:p>'),
            docx('<w:tbl><w:tr><w:tc><w:p><w:r><w:t>A &amp; B</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>C</w:t></w:r></w:p></w:tc></w:tr></w:tbl>'),
            docx('<w:p><w:r><w:t>Line</w:t><w:br/><w:t>break</w:t></w:r></w:p>'),
            docx(''),
            Blob.valueOf('not a zip file'),
            null
        };
        for (Blob b : samples) {
            System.assertEquals(DocxText.extract(b), FileTextService.docxText(b));
        }
        System.assert(FileTextService.docxText(samples[0]).contains('Karthik Iyer'));
    }

    @isTest
    static void lockedPdfChecksAreTheSameAsBefore() {
        List<Blob> samples = new List<Blob>{
            Blob.valueOf('%PDF-1.7 trailer << /Encrypt 12 0 R /Root 1 0 R >> %%EOF padding'),
            Blob.valueOf('%PDF-1.7 x/Encrypt 5 0 R /Filter /Standard /V 4 /O (x) /U (y) >> %%EOF'),
            Blob.valueOf('%PDF-1.7 xx/Encrypt << /Filter /Standard >> %%EOF padding padding'),
            Blob.valueOf('%PDF-1.7 normal resume about Encryption skills %%EOF padding padding'),
            Blob.valueOf('short'),
            null
        };
        for (Blob b : samples) {
            System.assertEquals(IntakeFileCheck.isLockedPdf(b), FileTextService.isLockedPdf(b), 'email/upload check');
            System.assertEquals(IntakeRouter.isPasswordProtectedPdf(b), FileTextService.isPasswordProtectedPdf(b), 'WhatsApp check');
        }
        System.assertEquals(true, FileTextService.isLockedPdf(samples[0]));
        System.assertEquals(false, FileTextService.isLockedPdf(samples[3]));
        System.assertEquals(IntakeFileCheck.buildPatterns(), FileTextService.buildLockPatterns());
    }

    @isTest
    static void lockedPdfChecksOnSavedFiles() {
        Service__c s = new Service__c(Name = 'x', Source_Channel__c = 'Email', Status__c = 'New');
        insert s;
        ContentVersion locked = version(fileOn(s.Id, 'locked', 'locked.pdf',
            Blob.valueOf('%PDF-1.7 trailer << /Encrypt 12 0 R /Filter /Standard /V 4 /O (a) /U (b) >> %%EOF')));
        ContentVersion word = version(fileOn(s.Id, 'cv', 'cv.docx', Blob.valueOf('not a pdf at all, just text')));
        System.assertEquals(IntakeFileCheck.isLockedPdf(locked), FileTextService.isLockedPdf(locked));
        System.assertEquals(true, FileTextService.isLockedPdf(locked));
        System.assertEquals(true, FileTextService.isLockedPdf(locked), 'second call uses the cache');
        System.assertEquals(false, FileTextService.isLockedPdf(word));
        System.assertEquals(false, FileTextService.isLockedPdf((ContentVersion) null));
        System.assertEquals(IntakeRouter.isPasswordProtectedPdfVersion(locked), FileTextService.isPasswordProtectedPdf(locked));
        System.assertEquals(IntakeRouter.isPasswordProtectedPdfVersion(word), FileTextService.isPasswordProtectedPdf(word));
        System.assertEquals(false, FileTextService.isPasswordProtectedPdf((ContentVersion) null));
    }

    @isTest
    static void fileTypeIsTheSameAsParseEmail() {
        List<List<String>> samples = new List<List<String>>{
            new List<String>{ 'CV.PDF', null }, new List<String>{ 'resume', 'application/pdf' },
            new List<String>{ 'jd', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' },
            new List<String>{ 'old', 'application/msword' }, new List<String>{ 'photo', 'image/png; name=x' },
            new List<String>{ 'a.toolongext', null }, new List<String>{ null, null }, new List<String>{ 'x.docx', 'text/plain' }
        };
        for (List<String> s : samples) {
            System.assertEquals(parseEmail.extensionOf(s[0], s[1]), FileTextService.fileType(s[0], s[1]), String.valueOf(s));
        }
    }

    @isTest
    static void textToPdfBehavesLikeBodyAsPdf() {
        System.assertEquals(parseEmail.bodyAsPdf('Title', 'Some text'), FileTextService.textToPdf('Title', 'Some text'),
            'both return null in tests unless switched on');
        FileTextService.pdfInTests = true;
        Blob pdf = FileTextService.textToPdf(null, 'Line 1\nLine <2> & 3');
        System.assertNotEquals(null, pdf);
        System.assert(pdf.size() > 0);
    }

    // ---------------- text copy ----------------

    @isTest
    static void textCopyIsMadeOnceAndOnlyWithEnoughText() {
        Service__c s = new Service__c(Name = 'cv.docx', Source_Channel__c = 'Email', Status__c = 'New');
        insert s;
        ContentVersion word = version(fileOn(s.Id, 'cv', 'cv.docx',
            docx('<w:p><w:r><w:t>Karthik Iyer, Full Stack Developer, Chennai, karthik.iyer@example.com, +91 90031 45678</w:t></w:r></w:p>')));
        System.assertEquals(false, FileTextService.hasTextCopy(s.Id));
        System.assertEquals(false, FileTextService.createTextCopy(s.Id, word, 5000), 'not enough text');
        System.assertEquals(true, FileTextService.createTextCopy(s.Id, word, 50));
        System.assertEquals(true, FileTextService.hasTextCopy(s.Id));
        System.assertEquals(false, FileTextService.createTextCopy(s.Id, word, 50), 'never a second copy');

        ContentVersion copy = [SELECT Id, Title, FileExtension FROM ContentVersion
                               WHERE FirstPublishLocationId = :s.Id AND Title LIKE '%(text copy)'];
        System.assertEquals('cv (text copy)', copy.Title);
        System.assertEquals(true, FileTextService.isTextCopy(copy));
        System.assertEquals(IntakeProcessor.isTextCopy(copy), FileTextService.isTextCopy(copy));
        System.assertEquals(false, FileTextService.isTextCopy(word));
        System.assertEquals(IntakeProcessor.TEXT_COPY_SUFFIX, FileTextService.TEXT_COPY_SUFFIX);
    }
}