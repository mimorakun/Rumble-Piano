using System;
using System.Threading;
using System.Diagnostics;

// Absolute deadlines avoid accumulating API and sleep duration into each period.
static class PulseTiming {
 public static long Edge(double seconds,double hz,double duty){
  double cycles=seconds*hz;long whole=(long)Math.Floor(cycles);
  return whole*2+(cycles-whole>=duty?1:0);
 }
 public static double NextSeconds(long edge,double hz,double duty){return (edge/2+((edge&1)==0?duty:1.0))/hz;}
 public static void WaitUntil(long target,AutoResetEvent wake){
  if(target==0){wake.WaitOne(50);return;}
  while(true){
   double ms=(target-Stopwatch.GetTimestamp())*1000.0/Stopwatch.Frequency;
   if(ms<=0||wake.WaitOne(0))return;
   // Sleep for the coarse portion, then poll only the short final interval.
   // OS scheduling and controller transport still impose physical limits.
   if(ms>=1.5){if(wake.WaitOne(Math.Max(1,(int)(ms-.5))))return;}
   else Thread.SpinWait(64);
  }
 }
 static void Need(bool ok,string why){if(!ok)throw new Exception("Pulse timing: "+why);}
 public static void Tests(){
  foreach(double hz in new[]{5.0,16.3516,65.4064,130.8128,523.251,2000.0})
   foreach(double duty in new[]{.1,.5,.9})
    for(long edge=0;edge<20000;edge++){
     double next=NextSeconds(edge,hz,duty),epsilon=1e-7/hz;
     Need(Edge(next-epsilon,hz,duty)==edge,"state before boundary");
     Need(Edge(next+epsilon,hz,duty)==edge+1,"state after boundary");
     Need(NextSeconds(edge+1,hz,duty)>next,"monotonic absolute deadlines");
    }
  Need(Edge(.101,5,.5)==1&&Edge(.201,5,.5)==2,"5Hz diagnostic");
  Need(Edge(.046,100,.1)==9,"late wake skips obsolete edges");
  // Wake-up must interrupt even a distant edge deadline, for stop/restart.
  using(var wake=new AutoResetEvent(true)){
   var w=Stopwatch.StartNew();WaitUntil(Stopwatch.GetTimestamp()+Stopwatch.Frequency*60,wake);
   Need(w.Elapsed.TotalSeconds<2,"interruptible deadline");
  }
  System.IO.File.WriteAllText(System.IO.Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"pulse-test-result.txt"),"PASS: 360,000 edge boundaries at 5-2000 Hz, 10/50/90% duty; absolute deadlines; late-wake phase; interruptible wait. Software tests only; no controller output or acoustic validation.");
 }
}
