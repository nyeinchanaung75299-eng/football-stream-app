const myanmarOffset=Duration(hours:6,minutes:30);
DateTime myanmarTime(DateTime instant)=>instant.toUtc().add(myanmarOffset);
