//+------------------------------------------------------------------+
//|                                                MeanRenkoDiag.mq4 |
//| Prints what the terminal returns for M1 data and the last tick,   |
//| for comparing a stalled symbol with a working one.                |
//+------------------------------------------------------------------+
#property strict

void Report(const string sym)
  {
   MqlTick tk;
   bool okTick=SymbolInfoTick(sym,tk);
   ResetLastError();
   int bars=iBars(sym,PERIOD_M1);
   int e1=GetLastError();
   datetime t0=iTime(sym,PERIOD_M1,0);
   MqlRates r[];
   ArraySetAsSeries(r,true);
   ResetLastError();
   int got=CopyRates(sym,PERIOD_M1,0,1,r);
   int e2=GetLastError();
   MqlRates s[];
   ArraySetAsSeries(s,false);
   ResetLastError();
   int gotRange=CopyRates(sym,PERIOD_M1,TimeCurrent()-3600,TimeCurrent()+86400*7,s);
   int e3=GetLastError();
   string line=StringFormat("DIAG %s now=%s tick=%d %s bid=%.5f | iBars=%d err=%d iTime0=%s | CopyRates(0,1)=%d err=%d t=%s c=%.5f v=%I64d | CopyRates(range)=%d err=%d last=%s",
               sym,TimeToString(TimeCurrent(),TIME_SECONDS),okTick,TimeToString(tk.time,TIME_SECONDS),tk.bid,
               bars,e1,TimeToString(t0,TIME_DATE|TIME_SECONDS),got,e2,got>0?TimeToString(r[0].time,TIME_SECONDS):"-",got>0?r[0].close:0.0,got>0?r[0].tick_volume:0,
               gotRange,e3,gotRange>0?TimeToString(s[gotRange-1].time,TIME_SECONDS):"-");
   int h=FileOpen("MeanRenkoDiag.txt",FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI);
   if(h>=0)
     {
      FileSeek(h,0,SEEK_END);
      FileWriteString(h,line+"\r\n");
      FileClose(h);
     }
  }

void Charts()
  {
   string out="CHARTS";
   long id=ChartFirst();
   while(id>=0)
     {
      out+=StringFormat(" | %s,%d%s:",ChartSymbol(id),ChartPeriod(id),ChartGetInteger(id,CHART_IS_OFFLINE)!=0 ? "(offline,mode="+(string)ChartGetInteger(id,CHART_MODE)+")" : "");
      int windows=(int)ChartGetInteger(id,CHART_WINDOWS_TOTAL);
      for(int w=0; w<windows; w++)
         for(int i=0; i<ChartIndicatorsTotal(id,w); i++)
            out+=" ["+ChartIndicatorName(id,w,i)+"]";
      id=ChartNext(id);
     }
   int h=FileOpen("MeanRenkoDiag.txt",FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI);
   if(h>=0)
     {
      FileSeek(h,0,SEEK_END);
      FileWriteString(h,out+"\r\n");
      FileClose(h);
     }
  }

void OnStart()
  {
   Sleep(15000);
   Charts();
   for(int i=0; i<6; i++)
     {
      Report("EURUSD");
      Report("GBPCHF");
      Sleep(5000);
     }
  }
//+------------------------------------------------------------------+
