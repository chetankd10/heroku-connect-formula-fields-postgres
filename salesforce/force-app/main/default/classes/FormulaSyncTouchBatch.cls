/**
 * Option B: scheduled job that "touches" records so SystemModstamp changes and
 * Heroku Connect re-syncs their formula fields (TODAY()/NOW() formulas, or any
 * formula whose inputs changed without the record itself being edited).
 *
 * Writes the current time to a DateTime touch field. A real value change is used
 * because a no-op save does not reliably bump SystemModstamp.
 *
 * Usage (anonymous Apex), daily at 01:00:
 *   FormulaSyncTouchBatch.schedule('Contact', null, 'Formula_Sync_Touch__c', '0 0 1 * * ?');
 * Run once now:
 *   Database.executeBatch(new FormulaSyncTouchBatch('Contact', null, 'Formula_Sync_Touch__c'), 200);
 *
 * whereClause limits the touch to records that need it (without the WHERE keyword),
 * e.g. 'CreatedDate = LAST_N_DAYS:90'. Null touches every record.
 */
public with sharing class FormulaSyncTouchBatch implements Database.Batchable<SObject>, Schedulable {
    private final String objectName;
    private final String whereClause;
    private final String touchField;
    private final Integer scopeSize;

    public FormulaSyncTouchBatch(String objectName, String whereClause, String touchField) {
        this(objectName, whereClause, touchField, 200);
    }

    public FormulaSyncTouchBatch(String objectName, String whereClause, String touchField, Integer scopeSize) {
        this.objectName = objectName;
        this.whereClause = whereClause;
        this.touchField = touchField;
        this.scopeSize = scopeSize;
    }

    public static Id schedule(String objectName, String whereClause, String touchField, String cron) {
        return System.schedule(
            'Formula sync touch - ' + objectName,
            cron,
            new FormulaSyncTouchBatch(objectName, whereClause, touchField)
        );
    }

    // Schedulable
    public void execute(SchedulableContext sc) {
        Database.executeBatch(this, scopeSize);
    }

    // Batchable
    public Database.QueryLocator start(Database.BatchableContext bc) {
        // Names come from the caller (admin/Apex), not user input; validate them anyway.
        Schema.SObjectType t = Schema.getGlobalDescribe().get(objectName);
        if (t == null || !t.getDescribe().fields.getMap().containsKey(touchField)) {
            throw new FormulaSyncTouchException('Unknown object or touch field: ' + objectName + '.' + touchField);
        }
        String soql = 'SELECT Id FROM ' + String.escapeSingleQuotes(objectName);
        if (String.isNotBlank(whereClause)) {
            soql += ' WHERE ' + whereClause;
        }
        return Database.getQueryLocator(soql);
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        Datetime now = Datetime.now();
        List<SObject> toUpdate = new List<SObject>();
        for (SObject rec : scope) {
            SObject touch = rec.getSObjectType().newSObject(rec.Id);
            touch.put(touchField, now);
            toUpdate.add(touch);
        }
        // allOrNone=false: one locked or invalid record must not fail the whole chunk.
        List<Database.SaveResult> results = Database.update(toUpdate, false);
        Integer failed = 0;
        for (Integer i = 0; i < results.size(); i++) {
            if (!results[i].isSuccess()) {
                failed++;
                System.debug(LoggingLevel.ERROR, 'Touch failed for ' + toUpdate[i].Id + ': ' + results[i].getErrors()[0].getMessage());
            }
        }
        if (failed > 0) {
            System.debug(LoggingLevel.WARN, 'FormulaSyncTouchBatch: ' + failed + ' of ' + results.size() + ' records failed in this chunk');
        }
    }

    public void finish(Database.BatchableContext bc) {
        AsyncApexJob job = [SELECT Status, NumberOfErrors, JobItemsProcessed, TotalJobItems FROM AsyncApexJob WHERE Id = :bc.getJobId()];
        System.debug('FormulaSyncTouchBatch finished: ' + job.Status + ', batches ' + job.JobItemsProcessed + '/' + job.TotalJobItems + ', errors ' + job.NumberOfErrors);
    }

    public class FormulaSyncTouchException extends Exception {}
}
