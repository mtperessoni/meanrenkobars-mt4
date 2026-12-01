//+------------------------------------------------------------------+
//|                                              MeanRenko/Engine.mqh |
//|                                                     Internal use |
//| Mean Renko brick engine shared by the builder and its test script.|
//| Prices are integer points, so every level stays on the grid.      |
//+------------------------------------------------------------------+
#property strict

#define MR_FLAG_GAP     1   // the whole body was jumped over: no trade inside it
#define MR_FLAG_COARSE  2   // built from H1/H4/... candles, intrabar order is a guess

struct MRBrick
  {
   datetime          time;
   datetime          closeTime;
   long              o;
   long              h;
   long              l;
   long              c;
   long              ticks;
   int               flags;
  };

class CMeanRenko
  {
public:
   long              brick;
   long              half;
   bool              has;
   MRBrick           cur;
   datetime          lastTime;
   MRBrick           upd[];
   int               updCount;
   long              totalClosed;
   bool              coarse;

                     CMeanRenko(void) { brick=0; half=0; Reset(); }

   void              Setup(const long brickPoints)
     {
      brick=brickPoints;
      half=brickPoints/2;
      Reset();
     }

   void              Reset(void)
     {
      has=false;
      lastTime=0;
      updCount=0;
      totalClosed=0;
      coarse=false;
      ZeroMemory(cur);
      ArrayResize(upd,64);
     }

   void              Resume(const MRBrick &open)
     {
      cur=open;
      has=true;
      lastTime=open.time;
     }

   void              Begin(void) { updCount=0; }

   // jump=true when no trade happened between the previous price and this one
   // (a candle open after the previous close, or a live tick).
   void              Price(const long p,const datetime t,const bool jump)
     {
      if(!has)
        {
         long m=(long)MathRound((double)p/half)*half;
         Open(m,t);
        }
      bool openedHere=false;
      while(true)
        {
         bool up=(p>cur.o+brick);
         bool down=(p<cur.o-brick);
         if(!up && !down)
           {
            if(p>cur.h) cur.h=p;
            if(p<cur.l) cur.l=p;
            cur.c=p;
            return;
           }
         long c=up ? cur.o+brick : cur.o-brick;
         if(up) cur.h=c; else cur.l=c;
         cur.c=c;
         cur.closeTime=t;
         if(jump && openedHere)
            cur.flags|=MR_FLAG_GAP;
         if(coarse)
            cur.flags|=MR_FLAG_COARSE;
         if(updCount>=ArraySize(upd))
            ArrayResize(upd,updCount*2);
         upd[updCount++]=cur;
         totalClosed++;
         Open((cur.o+c)/2,t);
         openedHere=true;
        }
     }

   // The update's volume is shared equally by every brick it touched (the closed ones and
   // the one left open), with the remainder on the open brick.
   void              End(long vol)
     {
      if(vol<0)
         vol=0;
      long n=updCount+1;
      long q=vol/n;
      for(int i=0; i<updCount; i++)
         upd[i].ticks+=q;
      cur.ticks+=vol-q*(n-1);
      if(coarse)
         cur.flags|=MR_FLAG_COARSE;
     }

   // Path inside a candle: bullish or doji O-L-H-C, bearish O-H-L-C.
   void              Candle(const datetime t,const long o,const long h,const long l,const long c,const long vol,const bool isCoarse)
     {
      coarse=isCoarse;
      Begin();
      Price(o,t,true);
      if(c>=o)
        {
         Price(l,t,false);
         Price(h,t,false);
        }
      else
        {
         Price(h,t,false);
         Price(l,t,false);
        }
      Price(c,t,false);
      End(vol);
      coarse=false;
     }

private:
   void              Open(const long o,const datetime t)
     {
      cur.o=o;
      cur.h=o;
      cur.l=o;
      cur.c=o;
      cur.ticks=0;
      cur.flags=0;
      cur.closeTime=0;
      // Several bricks can complete on one price; each gets its own second so the chart keeps them apart.
      cur.time=(lastTime>0 && t<=lastTime) ? lastTime+1 : t;
      lastTime=cur.time;
      has=true;
     }
  };
//+------------------------------------------------------------------+
