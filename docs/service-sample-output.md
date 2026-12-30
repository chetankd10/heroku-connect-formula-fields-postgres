# formula-calc-service: sample output

Captured 2026-12-30 against a demo org and its Heroku Connect database. Sections 2 and 8 are
laid out as tables here; the service returns one JSON object per line.

```
### 1. Metadata sync from Salesforce (POST /sync-metadata)
{"object":"Account","fields":69,"formulas":1}
{"object":"Contact","fields":65,"formulas":3}

### 2. Get formula fields: Contact (GET /formula-fields?object=Contact)
Acct_Name_F__c          Account.Name                                  cross-object     supported  metadata-api
Age_Days_F__c           TODAY() - DATEVALUE(CreatedDate)              time-dependent   supported  metadata-api
Mins_Since_Created_F__c ROUND((NOW() - CreatedDate) * 1440, 0)        time-dependent   supported  metadata-api
### 2b. Account
Name_Len_F__c           LEN(Name)                                     self             supported  metadata-api

### 3. Cross-object: contact 0035j00001DS4DqAAL (POST /calculate)
Acct_Name_F__c   calculated: "Pyramid Construction RENAMED"   stored: "Pyramid Construction Inc."   changed: true

### 4. Same-object: Account
0015j00001HbrM7AAJ   Name_Len_F__c  calculated 28  stored 28  changed false
0015j00001HbrMCAAZ   Name_Len_F__c  calculated 21  stored 21  changed false
0015j00001HbrMAAAZ   Name_Len_F__c  calculated 22  stored 22  changed false

### 5. Time-dependent: same contact
Age_Days_F__c            calculated 1167     stored 1167     changed false
Mins_Since_Created_F__c  calculated 1680223  stored 1680081  changed true

### 6. Non-formula field (LastName)
{"count":0,"not_formula_fields":["LastName"]}

### 7. Lazy evaluation (Account, maxAgeMinutes huge)
0015j00001HbrM7AAJ  Name_Len_F__c 28/28  recalculated: false  (age 155 min)
0015j00001HbrMAAAZ  Name_Len_F__c 22/22  recalculated: false  (age 183 min)

### 8. Verify (GET /verify?object=...)
Contact.Acct_Name_F__c           cross-object    checked 41  stale 1   (Pyramid Construction Inc. -> RENAMED)
Contact.Age_Days_F__c            time-dependent  checked 41  stale 0
Contact.Mins_Since_Created_F__c  time-dependent  checked 41  stale 41  (e.g. 1147182 -> 1147325)
Account.Name_Len_F__c            self            checked 19  stale 0

### 9. Unsupported formulas
IMAGE("http://x/a.png","a")            supported: false   function IMAGE()
VLOOKUP(LastName,LastName,LastName)    supported: false   function VLOOKUP()
LEN(LastName)                          supported: true
```
