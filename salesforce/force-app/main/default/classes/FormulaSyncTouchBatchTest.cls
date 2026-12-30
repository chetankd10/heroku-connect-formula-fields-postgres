@IsTest
private class FormulaSyncTouchBatchTest {
    @TestSetup
    static void setup() {
        Account a = new Account(Name = 'Touch Acct');
        insert a;
        List<Contact> cs = new List<Contact>();
        for (Integer i = 0; i < 5; i++) {
            cs.add(new Contact(LastName = 'T' + i, AccountId = a.Id));
        }
        insert cs;
    }

    @IsTest
    static void touchesAllRecords() {
        Test.startTest();
        Database.executeBatch(new FormulaSyncTouchBatch('Contact', null, 'Formula_Sync_Touch__c'), 200);
        Test.stopTest();
        System.assertEquals(5, [SELECT COUNT() FROM Contact WHERE Formula_Sync_Touch__c != NULL]);
    }

    @IsTest
    static void whereClauseLimitsTouch() {
        Test.startTest();
        Database.executeBatch(new FormulaSyncTouchBatch('Contact', 'LastName = \'T0\'', 'Formula_Sync_Touch__c'), 200);
        Test.stopTest();
        System.assertEquals(1, [SELECT COUNT() FROM Contact WHERE Formula_Sync_Touch__c != NULL]);
    }

    @IsTest
    static void schedulesJob() {
        Test.startTest();
        Id jobId = FormulaSyncTouchBatch.schedule('Contact', null, 'Formula_Sync_Touch__c', '0 0 1 * * ?');
        Test.stopTest();
        System.assertEquals(1, [SELECT COUNT() FROM CronTrigger WHERE Id = :jobId]);
    }

    @IsTest
    static void badFieldThrows() {
        Boolean threw = false;
        try {
            Test.startTest();
            new FormulaSyncTouchBatch('Contact', null, 'No_Such_Field__c').start(null);
            Test.stopTest();
        } catch (FormulaSyncTouchBatch.FormulaSyncTouchException e) {
            threw = true;
        }
        System.assert(threw);
    }
}
