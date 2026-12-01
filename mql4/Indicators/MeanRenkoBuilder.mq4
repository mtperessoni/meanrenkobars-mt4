//+------------------------------------------------------------------+
//|                                             MeanRenkoBuilder.mq4 |
//|                                                     Internal use |
//+------------------------------------------------------------------+
#property copyright   "Internal use"
#property version     "2.00"
#property description "Builds Mean Renko bricks into an offline chart (File > Open Offline)."
#property description "Each brick opens at the middle of the previous brick and closes"
#property description "when price moves strictly beyond open +/- brick size."
#property strict
#property indicator_chart_window
#property indicator_buffers 0

#include <MeanRenko/Engine.mqh>

// Unattended test runs define MR_QUIET so messages go to the journal instead of a popup.
#ifdef MR_QUIET
void QuietNotify(const string msg)
  {
   Print(msg);
   int h=FileOpen("MeanRenkoBuilderNotify.txt",FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ|FILE_SHARE_WRITE);
   if(h<0)
      return;
   FileSeek(h,0,SEEK_END);
   FileWriteString(h,TimeToString(TimeLocal(),TIME_SECONDS)+" "+_Symbol+" "+msg+"\r\n");
   FileClose(h);
  }
#define Notify QuietNotify
#else
#define Notify Alert
#endif

enum ENUM_BRICK_UNIT
  {
   UNIT_PIPS=0,    // Pips (10 points on 3 and 5 digit symbols)
   UNIT_POINTS=1   // Points
  };

enum ENUM_VOLUME_MODE
  {
   VOL_TICKS=0,      // Ticks per brick
   VOL_PER_MINUTE=1  // Ticks per minute (duration-neutral, for PVSRA)
  };

input double           BrickSize      = 2.0;       // Brick size
input ENUM_BRICK_UNIT  BrickUnit      = UNIT_PIPS; // Brick size unit
input int              OfflinePeriod  = 63;        // Offline chart period (M63, M64, ...)
input int              MaxBricks      = 1000;      // Bricks kept in the offline chart
input ENUM_TIMEFRAMES  StartTimeframe = PERIOD_W1; // Coarsest timeframe used for old history
input ENUM_VOLUME_MODE VolumeMode     = VOL_TICKS; // Volume written to the offline chart
input bool             CandleMode     = true;      // Show the offline chart as candlesticks
input int              RefreshMs      = 1000;      // Refresh of the forming brick (ms)

#define HST_VERSION    401
#define HST_HEADER     148
#define HST_RECORD     60
#define MR_MAGIC       0x424B524D
#define MR_FORMAT      1
#define WARMUP_BRICKS  50
#define DATA_RETRIES   20
#define BACKOFF_MAX_MS 60000
#define CLOSED_REFRESH_MS 250
#define GAP_SETTLE_MS  5000

#define ST_STARTING 0
#define ST_LIVE     1
#define ST_STOPPED  2

CMeanRenko g_eng;
string     g_name;
string     g_fileName;
int        g_state=ST_STARTING;
int        g_dataTries=0;
uint       g_nextTry=0;
uint       g_backoff=0;
bool       g_alerted=false;

int        g_file=-1;
ulong      g_openPos=0;
long       g_records=0;

MqlRates   g_ring[];
int        g_ringHead=0;
int        g_ringCount=0;

datetime   g_m1Time=0;
long       g_m1Vol=0;
long       g_m1Hi=0;
long       g_m1Lo=0;

datetime   g_gapTo=0;
int        g_gapCount=-1;
uint       g_gapSince=0;

long       g_chartId=-1;
bool       g_dirty=false;
bool       g_dirtyClosed=false;
uint       g_lastRefresh=0;

//+------------------------------------------------------------------+
long   ToPts(const double price) { return (long)MathRound(price/_Point); }
double ToPrice(const long pts) { return NormalizeDouble(pts*_Point,_Digits); }
long   LMax(const long a,const long b) { return a>b ? a : b; }
long   LMin(const long a,const long b) { return a<b ? a : b; }
bool   Due(const uint at) { return (int)(GetTickCount()-at)>=0; }

//+------------------------------------------------------------------+
int OnInit()
  {
   if(OfflinePeriod<=0 || OfflinePeriod==1 || OfflinePeriod==5 || OfflinePeriod==15 || OfflinePeriod==30 ||
      OfflinePeriod==60 || OfflinePeriod==240 || OfflinePeriod==1440 || OfflinePeriod==10080 || OfflinePeriod==43200)
     {
      Notify("MeanRenkoBuilder: OfflinePeriod must not be a standard timeframe.");
      return(INIT_PARAMETERS_INCORRECT);
     }
   if(MaxBricks<10 || RefreshMs<100)
     {
      Notify("MeanRenkoBuilder: MaxBricks must be at least 10 and RefreshMs at least 100.");
      return(INIT_PARAMETERS_INCORRECT);
     }
   double unitPts=(BrickUnit==UNIT_POINTS) ? 1.0 : ((_Digits==3 || _Digits==5) ? 10.0 : 1.0);
   long brick=(long)MathRound(BrickSize*unitPts);
   // Opens sit on the middle of the previous brick, so the brick must split into whole points
   // or every level drifts half a point off the price grid.
   if(brick%2!=0)
     {
      brick++;
      Notify(StringFormat("MeanRenkoBuilder: brick rounded up to %d points so its middle stays on the price grid.",brick));
     }
   if(brick<2)
     {
      Notify("MeanRenkoBuilder: brick size is too small.");
      return(INIT_PARAMETERS_INCORRECT);
     }

   g_name=StringFormat("MeanRenkoBuilder %s,M%d",_Symbol,OfflinePeriod);
   g_fileName=_Symbol+(string)OfflinePeriod+".hst";
   IndicatorShortName(g_name);
   if(AnotherInstanceRuns())
     {
      Notify(StringFormat("MeanRenkoBuilder: another chart already builds %s M%d. Remove one of them.",_Symbol,OfflinePeriod));
      return(INIT_FAILED);
     }

   g_eng.Setup(brick);
   ArrayResize(g_ring,MaxBricks);
   g_state=ST_STARTING;
   g_dataTries=0;
   g_backoff=0;
   g_nextTry=GetTickCount();
   g_alerted=false;
   g_chartId=-1;

   EventSetMillisecondTimer(250);
   Step();
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   CloseFile();
  }

//+------------------------------------------------------------------+
int OnCalculate(const int rates_total,
                const int prev_calculated,
                const datetime &time[],
                const double &open[],
                const double &high[],
                const double &low[],
                const double &close[],
                const long &tick_volume[],
                const long &volume[],
                const int &spread[])
  {
   Step();
   return(rates_total);
  }

void OnTimer() { Step(); }

void Step()
  {
   if(g_state==ST_STARTING && Due(g_nextTry))
      Start();
   if(g_state==ST_LIVE)
      LiveUpdate();
   RefreshChart();
  }

//+------------------------------------------------------------------+
//| Instances and failures                                            |
//+------------------------------------------------------------------+
bool AnotherInstanceRuns()
  {
   long self=ChartID();
   long id=ChartFirst();
   while(id>=0)
     {
      int found=0;
      int windows=(int)ChartGetInteger(id,CHART_WINDOWS_TOTAL);
      for(int w=0; w<windows; w++)
         for(int i=ChartIndicatorsTotal(id,w)-1; i>=0; i--)
            if(ChartIndicatorName(id,w,i)==g_name)
               found++;
      if((id!=self && found>0) || found>1)
         return(true);
      id=ChartNext(id);
     }
   return(false);
  }

void Fail(const string msg,const bool permanent)
  {
   if(!g_alerted)
     {
      Notify("MeanRenkoBuilder: "+msg);
      g_alerted=true;
     }
   CloseFile();
   if(permanent)
     {
      g_state=ST_STOPPED;
      return;
     }
   g_state=ST_STARTING;
   g_backoff=(g_backoff==0) ? 1000 : (uint)MathMin(g_backoff*2,BACKOFF_MAX_MS);
   g_nextTry=GetTickCount()+g_backoff;
  }

void Recovered()
  {
   if(g_alerted)
      Print("MeanRenkoBuilder: recovered.");
   g_alerted=false;
   g_backoff=0;
  }

//+------------------------------------------------------------------+
//| Start: continue our existing file, or build a fresh one           |
//+------------------------------------------------------------------+
int Timeframes(int &tfs[])
  {
   int all[]= {PERIOD_M1,PERIOD_M5,PERIOD_M15,PERIOD_M30,PERIOD_H1,PERIOD_H4,PERIOD_D1,PERIOD_W1,PERIOD_MN1};
   int n=0;
   for(int i=0; i<ArraySize(all); i++)
      if(all[i]<=(int)StartTimeframe || all[i]==PERIOD_M1)
        {
         ArrayResize(tfs,n+1);
         tfs[n++]=all[i];
        }
   return(n);
  }

bool DataReady()
  {
   int tfs[];
   int n=Timeframes(tfs);
   bool ready=true;
   g_dataTries++;
   for(int i=0; i<n; i++)
     {
      ResetLastError();
      int bars=iBars(_Symbol,tfs[i]);
      datetime first=(bars>0) ? iTime(_Symbol,tfs[i],bars-1) : 0;
      if(bars<=0 || first==0 || GetLastError()==ERR_HISTORY_WILL_UPDATED)
        {
         if(tfs[i]==PERIOD_M1)
            return(false);
         ready=false;
        }
     }
   return(ready || g_dataTries>=DATA_RETRIES);
  }

void Start()
  {
   if(!DataReady())
     {
      g_nextTry=GetTickCount()+250;
      if(g_dataTries==DATA_RETRIES*4)
         Print("MeanRenkoBuilder: still waiting for M1 history.");
      return;
     }

   int kind=InspectFile();
   if(kind<0)
     {
      Fail(StringFormat("%s belongs to another tool. Choose another OfflinePeriod.",g_fileName),true);
      return;
     }
   // Writers open the file without write sharing, so this fails while another chart builds it.
   int probe=FileOpenHistory(g_fileName,FILE_BIN|FILE_READ|FILE_WRITE|FILE_SHARE_READ|FILE_ANSI);
   if(probe<0)
     {
      Fail(StringFormat("%s is in use, probably by another MeanRenkoBuilder with the same OfflinePeriod.",g_fileName),false);
      return;
     }
   FileClose(probe);
   bool ok=(kind==1) ? ResumeFile() : BuildFresh();
   if(!ok)
      return;
   Recovered();
   g_state=ST_LIVE;
   g_dirty=true;
   g_dirtyClosed=true;
  }

// 1 = our file with the same settings, 0 = absent, empty or ours with other settings, -1 = foreign.
int InspectFile()
  {
   int h=FileOpenHistory(g_fileName,FILE_BIN|FILE_READ|FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_ANSI);
   if(h<0)
      return(0);
   ulong size=FileSize(h);
   if(size<=HST_HEADER)
     {
      FileClose(h);
      return(0);
     }
   int version=FileReadInteger(h,LONG_VALUE);
   FileReadString(h,64);
   string sym=FileReadString(h,12);
   int period=FileReadInteger(h,LONG_VALUE);
   int digits=FileReadInteger(h,LONG_VALUE);
   FileReadInteger(h,LONG_VALUE);
   FileReadInteger(h,LONG_VALUE);
   int u[13];
   FileReadArray(h,u,0,13);
   FileClose(h);
   if(version!=HST_VERSION || u[0]!=MR_MAGIC)
      return(-1);
   if(sym!=_Symbol || period!=OfflinePeriod || digits!=_Digits || u[1]!=g_eng.brick ||
      u[2]!=MR_FORMAT || u[3]!=(int)VolumeMode || (size-HST_HEADER)%HST_RECORD!=0)
     {
      Print("MeanRenkoBuilder: settings changed, rebuilding ",g_fileName);
      return(0);
     }
   return(1);
  }

bool ResumeFile()
  {
   g_file=FileOpenHistory(g_fileName,FILE_BIN|FILE_READ|FILE_WRITE|FILE_SHARE_READ|FILE_ANSI);
   if(g_file<0)
     {
      Fail(StringFormat("cannot open %s (error %d).",g_fileName,GetLastError()),false);
      return(false);
     }
   int u[13];
   FileSeek(g_file,HST_HEADER-13*4,SEEK_SET);
   FileReadArray(g_file,u,0,13);
   g_records=(long)((FileSize(g_file)-HST_HEADER)/HST_RECORD);

   g_ringHead=0;
   g_ringCount=0;
   long closed=g_records-1;
   long from=LMax(0,closed-MaxBricks);
   FileSeek(g_file,(long)(HST_HEADER+from*HST_RECORD),SEEK_SET);
   for(long i=from; i<closed; i++)
     {
      MqlRates r;
      FileReadStruct(g_file,r);
      PushRing(r);
     }
   MqlRates last;
   FileReadStruct(g_file,last);
   MRBrick open;
   ZeroMemory(open);
   open.time=last.time;
   open.o=ToPts(last.open);
   open.h=ToPts(last.high);
   open.l=ToPts(last.low);
   open.c=ToPts(last.close);
   open.ticks=last.real_volume;
   open.flags=last.spread;
   g_eng.Setup(g_eng.brick);
   g_eng.Resume(open);
   g_openPos=(ulong)(HST_HEADER+closed*HST_RECORD);

   g_m1Time=(datetime)u[4];
   g_m1Vol=u[5];
   g_m1Hi=open.o+u[6];
   g_m1Lo=open.o+u[7];
   PrintFormat("MeanRenkoBuilder: %s M%d resumed at %s with %d bricks.",_Symbol,OfflinePeriod,TimeToString(open.time,TIME_DATE|TIME_SECONDS),g_ringCount);
   return(true);
  }

// Build only as far back as needed: double the window until it yields enough bricks.
// The grid is absolute, so a later start converges to the same bricks within a few of them.
bool BuildFresh()
  {
   int tfs[];
   int n=Timeframes(tfs);
   datetime earliest=iTime(_Symbol,PERIOD_M1,iBars(_Symbol,PERIOD_M1)-1);
   for(int i=0; i<n; i++)
     {
      int bars=iBars(_Symbol,tfs[i]);
      datetime first=(bars>0) ? iTime(_Symbol,tfs[i],bars-1) : 0;
      if(first>0 && first<earliest)
         earliest=first;
     }
   datetime now=iTime(_Symbol,PERIOD_M1,0);
   for(int days=2; ; days*=2)
     {
      datetime from=now-(datetime)days*86400;
      if(from<earliest || days>=40000)
         from=earliest;
      g_eng.Setup(g_eng.brick);
      g_ringHead=0;
      g_ringCount=0;
      g_m1Time=0;
      if(!ProcessFrom(from,false))
        {
         Fail("M1 history could not be read.",false);
         return(false);
        }
      if(g_eng.totalClosed>=MaxBricks+WARMUP_BRICKS || from<=earliest)
         break;
     }
   if(!g_eng.has || !WriteAll())
      return(false);
   PrintFormat("MeanRenkoBuilder: %s M%d built, %d bricks of %d points.",_Symbol,OfflinePeriod,g_ringCount,g_eng.brick);
   return(true);
  }

// Feeds every candle from `from` onwards, using for each period the finest timeframe that covers it.
bool ProcessFrom(const datetime from,const bool write)
  {
   int tfs[];
   int n=Timeframes(tfs);
   datetime first[];
   ArrayResize(first,n);
   for(int i=0; i<n; i++)
     {
      int bars=iBars(_Symbol,tfs[i]);
      first[i]=(bars>0) ? iTime(_Symbol,tfs[i],bars-1) : 0;
     }
   datetime limit=TimeCurrent()+86400*7;
   bool gotM1=false;
   for(int i=n-1; i>=0; i--)
     {
      datetime lim=limit;
      for(int j=0; j<i; j++)
         if(first[j]>0 && first[j]<lim)
            lim=first[j];
      if(first[i]==0 || lim<=from)
         continue;
      MqlRates r[];
      ArraySetAsSeries(r,false);
      datetime start=(from>first[i]) ? from : first[i];
      int got=CopyRates(_Symbol,tfs[i],start,lim-1,r);
      if(got<=0)
         continue;
      int sec=(tfs[i]==PERIOD_MN1) ? 31*86400 : tfs[i]*60;
      bool coarse=(tfs[i]!=PERIOD_M1);
      for(int k=0; k<got; k++)
        {
         if(r[k].time<from || r[k].time>=lim)
            continue;
         if(coarse && r[k].time+sec>lim)
            continue;
         g_eng.Candle(r[k].time,ToPts(r[k].open),ToPts(r[k].high),ToPts(r[k].low),ToPts(r[k].close),r[k].tick_volume,coarse);
         if(!Commit(write))
            return(false);
        }
      if(!coarse)
        {
         gotM1=true;
         g_m1Time=r[got-1].time;
         g_m1Vol=r[got-1].tick_volume;
         g_m1Hi=ToPts(r[got-1].high);
         g_m1Lo=ToPts(r[got-1].low);
        }
     }
   return(gotM1 || g_m1Time>0);
  }

//+------------------------------------------------------------------+
//| Live: follow the forming M1 candle so ticks the terminal skipped  |
//| still reach the bricks through its high and low.                  |
//+------------------------------------------------------------------+
void LiveUpdate()
  {
   MqlRates cur[];
   ArraySetAsSeries(cur,true);
   if(CopyRates(_Symbol,PERIOD_M1,0,1,cur)!=1)
      return;
   WarnIfM1Stalled(cur[0].time);
   if(cur[0].time!=g_m1Time)
     {
      if(cur[0].time-g_m1Time<=60 || GapSettled(cur[0].time))
         CatchUp();
      return;
     }
   long hi=ToPts(cur[0].high),lo=ToPts(cur[0].low),px=ToPts(cur[0].close);
   long vol=cur[0].tick_volume-g_m1Vol;
   if(hi==g_m1Hi && lo==g_m1Lo && px==g_eng.cur.c && vol<=0)
      return;
   datetime t=TimeCurrent();
   if(t<cur[0].time)
      t=cur[0].time;
   g_eng.Begin();
   CatchExtremes(hi,lo,px,t);
   g_eng.Price(px,t,true);
   g_eng.End(vol);
   g_m1Hi=LMax(g_m1Hi,hi);
   g_m1Lo=LMin(g_m1Lo,lo);
   g_m1Vol=cur[0].tick_volume;
   Commit(true);
  }

// The terminal can stop appending M1 bars while ticks keep coming, for example while an
// offline M1 chart of the symbol is open. Bricks then wait for M1, so say so once.
void WarnIfM1Stalled(const datetime m1Last)
  {
   static bool warned=false;
   MqlTick tk;
   if(!SymbolInfoTick(_Symbol,tk) || !IsConnected())
      return;
   bool stalled=(tk.time-m1Last>=180);
   if(stalled && !warned)
      Notify(StringFormat("MeanRenkoBuilder: %s M1 history stopped at %s while ticks arrive; bricks wait for it. Close any offline M1 chart of %s.",
                          _Symbol,TimeToString(m1Last,TIME_DATE|TIME_MINUTES),_Symbol));
   warned=stalled;
  }

// After a reconnect the first tick arrives before the terminal backfills the minutes it missed.
// Feeding the gap then would turn real candles into gap bricks, so wait until the terminal is
// connected, the history reports no pending update and the candle count has held for a while.
bool GapSettled(const datetime curTime)
  {
   if(!IsConnected())
     {
      g_gapCount=-1;
      return(false);
     }
   MqlRates r[];
   ResetLastError();
   int n=CopyRates(_Symbol,PERIOD_M1,g_m1Time,curTime,r);
   if(n<=0 || GetLastError()==ERR_HISTORY_WILL_UPDATED)
     {
      g_gapCount=-1;
      return(false);
     }
   if(curTime!=g_gapTo || n!=g_gapCount)
     {
      g_gapTo=curTime;
      g_gapCount=n;
      g_gapSince=GetTickCount();
      return(false);
     }
   return(GetTickCount()-g_gapSince>=GAP_SETTLE_MS);
  }

// Finishes the last candle seen (its unseen extremes, close and volume), then feeds every
// candle after it, falling back to coarser timeframes where M1 no longer reaches.
bool CatchUp()
  {
   int shift=(g_m1Time>0) ? iBarShift(_Symbol,PERIOD_M1,g_m1Time,true) : -1;
   if(shift>=0)
     {
      MqlRates last[];
      ArraySetAsSeries(last,true);
      if(CopyRates(_Symbol,PERIOD_M1,shift,1,last)==1)
        {
         long hi=ToPts(last[0].high),lo=ToPts(last[0].low),px=ToPts(last[0].close);
         datetime t=(g_eng.lastTime>last[0].time) ? g_eng.lastTime : last[0].time;
         g_eng.Begin();
         CatchExtremes(hi,lo,px,t);
         g_eng.Price(px,t,false);
         g_eng.End(last[0].tick_volume-g_m1Vol);
         g_m1Vol=last[0].tick_volume;
         g_m1Hi=LMax(g_m1Hi,hi);
         g_m1Lo=LMin(g_m1Lo,lo);
         if(!Commit(true))
            return(false);
        }
      if(shift==0)
         return(true);
     }
   return(ProcessFrom(g_m1Time+60,true));
  }

// A new candle high or low that no processed tick reached is fed before the latest price,
// the farther extreme first.
void CatchExtremes(const long hi,const long lo,const long px,const datetime t)
  {
   bool newHi=(hi>g_m1Hi && hi!=px);
   bool newLo=(lo<g_m1Lo && lo!=px);
   if(newHi && newLo)
     {
      bool hiFirst=(hi-px>=px-lo);
      g_eng.Price(hiFirst ? hi : lo,t,false);
      g_eng.Price(hiFirst ? lo : hi,t,false);
     }
   else if(newHi)
      g_eng.Price(hi,t,false);
   else if(newLo)
      g_eng.Price(lo,t,false);
  }

//+------------------------------------------------------------------+
//| Offline history file                                              |
//+------------------------------------------------------------------+
void ToRates(const MRBrick &b,const bool forming,MqlRates &r)
  {
   r.time=b.time;
   r.open=ToPrice(b.o);
   r.high=ToPrice(b.h);
   r.low=ToPrice(b.l);
   r.close=ToPrice(b.c);
   r.tick_volume=b.ticks;
   if(VolumeMode==VOL_PER_MINUTE)
     {
      long dur=(long)((forming ? TimeCurrent() : b.closeTime)-b.time);
      if(dur<1)
         dur=1;
      r.tick_volume=(b.ticks*60+dur/2)/dur;
     }
   r.spread=b.flags;
   r.real_volume=b.ticks;
  }

void PushRing(const MqlRates &r)
  {
   g_ring[g_ringHead]=r;
   g_ringHead=(g_ringHead+1)%MaxBricks;
   if(g_ringCount<MaxBricks)
      g_ringCount++;
  }

bool Commit(const bool write)
  {
   for(int i=0; i<g_eng.updCount; i++)
     {
      MqlRates r;
      ToRates(g_eng.upd[i],false,r);
      PushRing(r);
     }
   if(g_eng.updCount>0)
      g_dirtyClosed=true;
   g_dirty=true;
   if(!write)
      return(true);
   if(g_records>(long)MaxBricks*2)
      return(WriteAll());
   return(WriteUpdate());
  }

bool WriteHeader()
  {
   int u[13];
   ArrayInitialize(u,0);
   u[0]=MR_MAGIC;
   u[1]=(int)g_eng.brick;
   u[2]=MR_FORMAT;
   u[3]=(int)VolumeMode;
   u[4]=(int)g_m1Time;
   u[5]=(int)g_m1Vol;
   u[6]=(int)(g_m1Hi-g_eng.cur.o);
   u[7]=(int)(g_m1Lo-g_eng.cur.o);
   FileSeek(g_file,0,SEEK_SET);
   uint w=FileWriteInteger(g_file,HST_VERSION,LONG_VALUE);
   w+=FileWriteString(g_file,"(C) offline MeanRenkoBuilder",64);
   w+=FileWriteString(g_file,_Symbol,12);
   w+=FileWriteInteger(g_file,OfflinePeriod,LONG_VALUE);
   w+=FileWriteInteger(g_file,_Digits,LONG_VALUE);
   w+=FileWriteInteger(g_file,0,LONG_VALUE);
   w+=FileWriteInteger(g_file,0,LONG_VALUE);
   w+=FileWriteArray(g_file,u,0,13);
   return(w>0);
  }

bool WriteOpen()
  {
   g_openPos=FileTell(g_file);
   MqlRates o;
   ToRates(g_eng.cur,true,o);
   if(FileWriteStruct(g_file,o)!=HST_RECORD)
      return(false);
   return(WriteHeader());
  }

bool WriteAll()
  {
   CloseFile();
   g_file=FileOpenHistory(g_fileName,FILE_BIN|FILE_WRITE|FILE_SHARE_READ|FILE_ANSI);
   if(g_file<0)
     {
      Fail(StringFormat("cannot write %s (error %d).",g_fileName,GetLastError()),false);
      return(false);
     }
   bool ok=WriteHeader();
   int start=(g_ringHead-g_ringCount+MaxBricks)%MaxBricks;
   for(int i=0; i<g_ringCount && ok; i++)
     {
      MqlRates r=g_ring[(start+i)%MaxBricks];
      ok=(FileWriteStruct(g_file,r)==HST_RECORD);
     }
   ok=ok && WriteOpen();
   if(!ok)
     {
      Fail(StringFormat("write to %s failed (error %d).",g_fileName,GetLastError()),false);
      return(false);
     }
   g_records=g_ringCount+1;
   FileFlush(g_file);
   return(true);
  }

bool WriteUpdate()
  {
   if(g_file<0)
      return(false);
   FileSeek(g_file,(long)g_openPos,SEEK_SET);
   bool ok=true;
   for(int i=0; i<g_eng.updCount && ok; i++)
     {
      MqlRates r;
      ToRates(g_eng.upd[i],false,r);
      ok=(FileWriteStruct(g_file,r)==HST_RECORD);
     }
   ok=ok && WriteOpen();
   if(!ok)
     {
      Fail(StringFormat("write to %s failed (error %d), continuing from the file.",g_fileName,GetLastError()),false);
      return(false);
     }
   g_records+=g_eng.updCount;
   FileFlush(g_file);
   return(true);
  }

void CloseFile()
  {
   if(g_file>=0)
     {
      FileClose(g_file);
      g_file=-1;
     }
  }

//+------------------------------------------------------------------+
//| Offline chart window: closed bricks show at once, the forming     |
//| brick at most every RefreshMs, since each refresh reloads every   |
//| indicator on that chart.                                          |
//+------------------------------------------------------------------+
void FindChart()
  {
   long id=ChartFirst();
   while(id>=0)
     {
      if(ChartSymbol(id)==_Symbol && ChartPeriod(id)==OfflinePeriod && ChartGetInteger(id,CHART_IS_OFFLINE)!=0)
        {
         g_chartId=id;
         if(CandleMode)
            ChartSetInteger(id,CHART_MODE,CHART_CANDLES);
         ChartSetInteger(id,CHART_AUTOSCROLL,true);
         ChartSetInteger(id,CHART_SHIFT,true);
         ChartNavigate(id,CHART_END);
         return;
        }
      id=ChartNext(id);
     }
  }

void RefreshChart()
  {
   if(g_state!=ST_LIVE || !g_dirty)
      return;
   uint wait=g_dirtyClosed ? CLOSED_REFRESH_MS : (uint)RefreshMs;
   if(GetTickCount()-g_lastRefresh<wait)
      return;
   g_lastRefresh=GetTickCount();
   if(g_chartId>=0 && ChartPeriod(g_chartId)!=OfflinePeriod)
      g_chartId=-1;
   if(g_chartId<0)
      FindChart();
   if(g_chartId<0)
      return;
   ChartSetSymbolPeriod(g_chartId,_Symbol,OfflinePeriod);
   g_dirty=false;
   g_dirtyClosed=false;
  }
//+------------------------------------------------------------------+
