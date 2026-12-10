using System;
using System.IO;
using System.Drawing;
using System.Globalization;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using Windows.Gaming.Input;
using System.Diagnostics;
using System.Threading;

static class Program {
 [STAThread] static void Main(string[] args) {
  if(args.Length>0 && args[0]=="--test") { Tests.Run(); return; }
  if(args.Length>0 && args[0]=="--audio-test") {try{AudioTests.Run();}catch(Exception ex){File.WriteAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"audio-test-result.txt"),ex.ToString());}return;}
  if(args.Length>0 && args[0]=="--smoke") {try{Application.EnableVisualStyles();using(var f=new Piano()){if(args.Length>1)f.ImportForSmoke(args[1]);f.ShowInTaskbar=false;f.StartPosition=FormStartPosition.Manual;f.Location=new Point(-30000,-30000);f.Show();Application.DoEvents();using(var b=new Bitmap(f.Width,f.Height)){f.DrawToBitmap(b,new Rectangle(0,0,b.Width,b.Height));b.Save(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"ui.png"));}}File.WriteAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"smoke.txt"),"PASS: form construction, WinRT gamepad enumeration, render");}catch(Exception ex){File.WriteAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"smoke.txt"),ex.ToString());}finally{PulseDriver.Dispose();}return;}
  Application.EnableVisualStyles(); try{Application.Run(new Piano());}finally{PulseDriver.Dispose();}
 }
}
static class PulseDriver {
 static readonly AutoResetEvent wake=new AutoResetEvent(false); static readonly object gate=new object(); static Thread worker; static bool quit,enabled,lastOn;static int device;static int[] levels;
 static double hz,duty;static long epoch,deadline;
 static bool audioEnabled;static AudioSignal audio;static int audioMode,audioStrength,audioFrame=-1;
 static void EnsureWorker(){if(worker!=null)return;worker=new Thread(Loop){IsBackground=true,Name="Rumble signal"};worker.SetApartmentState(ApartmentState.MTA);worker.Start();}
 public static bool StartAudio(int i,AudioSignal signal,int mode,int strength){lock(gate){enabled=false;audioEnabled=false;Error="";if(!Pad.Send(i,0,0,0,0))return false;device=i;audio=signal;audioMode=mode;audioStrength=strength;audioFrame=-1;epoch=Stopwatch.GetTimestamp();pulseSession=false;audioEnabled=true;EnsureWorker();wake.Set();return true;}}
 public static double AudioPosition {get{lock(gate){return audioEnabled?(Stopwatch.GetTimestamp()-epoch)/(double)Stopwatch.Frequency:(audio==null?0:audio.Duration);}}}
 public static string Error="";
 [DllImport("winmm.dll")]static extern uint timeBeginPeriod(uint ms);
 [DllImport("winmm.dll")]static extern uint timeEndPeriod(uint ms);
 public static bool Gate(double seconds,double frequency,double fraction){return (seconds*frequency)%1.0 < fraction;}
 public static double Frequency(int pitch,int divisor){int[] offsets={0,2,4,5,7,9,11,12};return 261.625565*Math.Pow(2,offsets[pitch]/12.0)/divisor;}
 public static bool Start(int i,int[] v,double frequency,double fraction,double seconds){
  if(double.IsNaN(frequency)||double.IsInfinity(frequency)||frequency<=0||frequency>20000||double.IsNaN(fraction)||fraction<=0||fraction>=1||double.IsNaN(seconds)||double.IsInfinity(seconds)||seconds<=0||seconds>7200)throw new ArgumentOutOfRangeException("pulse");
  lock(gate){
  enabled=false;audioEnabled=false;Error="";sent=0;missed=0;edge=0;pulseSession=true;
  device=i;levels=(int[])v.Clone();hz=frequency;duty=fraction;epoch=Stopwatch.GetTimestamp();deadline=epoch+(long)(seconds*Stopwatch.Frequency);lastOn=true;
  if(!Pad.Send(i,v[0],v[1],v[2],v[3])){Pad.Silence();return false;}sent=1;enabled=true;
  EnsureWorker();wake.Set();return true;
 }}
 static long sent,missed,edge;static bool pulseSession;
 public static string Diagnostics {get{lock(gate){return pulseSession ? "PC側の指令 "+sent+"回 / 切替の取りこぼし "+missed+"回（実機の受信は未測定）" : "";}}}
 static void Loop(){bool resolution=timeBeginPeriod(1)==0;try{while(true){long target=0;lock(gate){if(quit)return;try{
   long t=Stopwatch.GetTimestamp();
   if(audioEnabled){double seconds=(t-epoch)/(double)Stopwatch.Frequency;int frame=(int)(seconds*AudioSignal.Rate);
    if(frame>=audio.Frames.Length){audioEnabled=false;Pad.Silence();}
    else{if(frame!=audioFrame){int value=AudioValue(audio.Frames[frame],audioStrength);int[] v=MotorLevels.Route(audioMode,value,value,value,value);if(!Pad.Send(device,v[0],v[1],v[2],v[3]))throw new Exception("波形の送信に失敗しました");audioFrame=frame;}target=epoch+(long)Math.Ceiling((frame+1)*Stopwatch.Frequency/(double)AudioSignal.Rate);}}
   else if(enabled){if(t>=deadline){enabled=false;Pad.Silence();}
    else{double seconds=(t-epoch)/(double)Stopwatch.Frequency;long current=PulseTiming.Edge(seconds,hz,duty);bool on=(current&1)==0;
     // Skip expired edges rather than sending a burst of stale commands.
     if(current>edge){missed+=Math.Max(0,current-edge-1);if(on!=lastOn){if(!Pad.Send(device,on?levels[0]:0,on?levels[1]:0,on?levels[2]:0,on?levels[3]:0))throw new Exception("振動の送信に失敗しました");sent++;lastOn=on;}else missed++;edge=current;}
     target=Math.Min(deadline,epoch+(long)Math.Ceiling(PulseTiming.NextSeconds(current,hz,duty)*Stopwatch.Frequency));}}
  }catch(Exception ex){Error=ex.Message;enabled=false;audioEnabled=false;Pad.Silence();wake.Set();}}
  PulseTiming.WaitUntil(target,wake);
 } }finally{if(resolution)timeEndPeriod(1);}}
 public static int AudioValue(float value,int strength){return (int)(Math.Max(0,Math.Min(1,value))*strength);}
 public static void Stop(){lock(gate){enabled=false;audioEnabled=false;Pad.Silence();wake.Set();}}
 public static void Dispose(){lock(gate){quit=true;enabled=false;audioEnabled=false;Pad.Silence();wake.Set();}if(worker!=null)worker.Join(1000);}
}
static class Pad {
 public static bool FourMotors;
 static Gamepad selected;
 static int lastX=-1;
 public static string Error="";
 public static void Refresh(int i) {selected=null; if(FourMotors && i>=0 && i<Gamepad.Gamepads.Count)selected=Gamepad.Gamepads[i];}
 public static bool Available(int i) {return FourMotors ? selected!=null : Connected(i);}
 public static bool Send(int i,int l,int r,int lt,int rt) {
  if(!FourMotors){lastX=i;return Set(i,l,r);}
  try {if(selected==null)return false;selected.Vibration=new GamepadVibration{LeftMotor=l/65535.0,RightMotor=r/65535.0,LeftTrigger=lt/65535.0,RightTrigger=rt/65535.0};return true;}
  catch(Exception ex){Error=ex.Message;return false;}
 }
 public static void Silence(){try{if(selected!=null)selected.Vibration=new GamepadVibration();}catch{}try{if(lastX>=0)Set(lastX,0,0);}catch{}lastX=-1;}
 [StructLayout(LayoutKind.Sequential)] public struct Vibration { public ushort Left,Right; }
 [StructLayout(LayoutKind.Sequential)] public struct State {public uint Packet; public ushort Buttons; public byte LT,RT; public short LX,LY,RX,RY;}
 [DllImport("xinput1_4.dll")] static extern uint XInputSetState(uint i,ref Vibration v);
 [DllImport("xinput1_4.dll")] static extern uint XInputGetState(uint i,out State s);
 public static bool Connected(int i) {State s; return XInputGetState((uint)i,out s)==0;}
 public static bool Set(int i,int l,int r) {var v=new Vibration{Left=(ushort)Math.Max(0,Math.Min(65535,l)),Right=(ushort)Math.Max(0,Math.Min(65535,r))};return XInputSetState((uint)i,ref v)==0;}
}
class Note {public int Pitch;public double Beats;}
static class Score {
 public static readonly string[] Names={"C4","D4","E4","F4","G4","A4","B4","C5"};
 public static List<Note> Parse(string input) {
  var result=new List<Note>();
  foreach(string raw in input.Split(new char[]{' ','\r','\n','\t',',','|'},StringSplitOptions.RemoveEmptyEntries)) {
   string[] part=raw.Split(':'); double beats=1;
   if(part.Length>2 || (part.Length==2 && (!double.TryParse(part[1],NumberStyles.Float,CultureInfo.InvariantCulture,out beats)||double.IsNaN(beats)||double.IsInfinity(beats)||beats<0.125||beats>16))) throw new Exception("長さは 0.125〜16 拍で指定してください: "+raw);
   string n=part[0].ToUpperInvariant(); int pitch=Array.IndexOf(Names,n);
   string[] jp={"ド","レ","ミ","ファ","ソ","ラ","シ","ド↑"}; if(pitch<0)pitch=Array.IndexOf(jp,part[0]);
   if(n=="R" || part[0]=="休")pitch=-1; else if(pitch<0)throw new Exception("使える音: C4 D4 E4 F4 G4 A4 B4 C5 R（ドレミ表記も可）: "+raw);
   result.Add(new Note{Pitch=pitch,Beats=beats}); if(result.Count>2048)throw new Exception("2048音以内にしてください。");
  }
  if(result.Count==0)throw new Exception("音符を入力してください。"); return result;
 }
}
class Piano:Form {
 AudioSignal loadedAudio;bool audioPlaying,audioBusy;Button audioOpen=new Button(),midiOpen=new Button();
 async void OpenAudio(){Stop();using(var d=new OpenFileDialog{Filter="音声ファイル|*.wav;*.mp3;*.m4a;*.aac;*.wma;*.flac|すべて|*.*"}){if(d.ShowDialog()!=DialogResult.OK)return;audioBusy=true;play.Enabled=false;audioOpen.Enabled=false;midiOpen.Enabled=false;songs.Enabled=false;status.Text="音声の低音波形を準備しています…";try{var signal=await AudioSignal.Load(d.FileName,160);if(IsDisposed)return;SetAudio(signal,d.FileName);}catch(Exception ex){if(!IsDisposed){status.Text="音声を読み込めません";MessageBox.Show(ex.Message);}}finally{audioBusy=false;if(!IsDisposed){play.Enabled=true;audioOpen.Enabled=true;midiOpen.Enabled=true;songs.Enabled=true;}}}}
 void SetAudio(AudioSignal signal,string path){TextMode();loadedAudio=signal;songs.SelectedIndex=-1;tempo.Enabled=false;tempoUnit.Text="—";pulse.Checked=false;pulse.Enabled=false;range.Enabled=false;duty.Enabled=false;editor.ReadOnly=true;editor.Text=Path.GetFileName(path)+Environment.NewLine+"パッドだけで再生：低音波形をモーターへ送ります。PCから音は出ません。"+Environment.NewLine+"原音・声・高音の再現はできません。モーターを選んで「演奏」。";midiParts.Items.Clear();midiParts.Items.Add("音声波形 / 低域160 Hz / スピーカー出力なし");midiParts.SelectedIndex=0;midiParts.Enabled=false;midiInfo.Text="音声 · "+signal.Duration.ToString("F1")+"秒";status.Text="音声を読み込みました";}
 void PlayAudio(){Stop();try{Pad.Refresh(devices.SelectedIndex);if(!Pad.Available(devices.SelectedIndex)){status.Text="パッドが未接続です";return;}if(!Pad.FourMotors&&motor.SelectedIndex>=3){status.Text="トリガーは4モーター方式を選択";return;}if(PulseDriver.StartAudio(devices.SelectedIndex,loadedAudio,motor.SelectedIndex,(int)(60000*power.Value/100.0))){audioPlaying=true;play.Text="音声波形 再生中";}else status.Text="振動を送信できません";}catch(Exception ex){Stop();MessageBox.Show(ex.Message);}}
 void AudioTick(){double t=PulseDriver.AudioPosition;if(t>=loadedAudio.Duration){Stop();return;}now.Text=t.ToString("F1")+" / "+loadedAudio.Duration.ToString("F1")+" 秒";progress.Value=Math.Min(100,(int)(100*t/loadedAudio.Duration));}
 MidiSong midi; List<MidiSlice> midiSlices; bool midiPlaying; MidiPlayback midiPlayback;CheckBox midiSound=new CheckBox();NumericUpDown syncOffset=new NumericUpDown();Button pauseMidi=new Button();
 public void ImportForSmoke(string path){if(Path.GetExtension(path)==".wav"){SetAudio(AudioSignal.FromWav(path,160),path);return;}OpenMidi(path);if(!editor.ReadOnly||midiSlices==null||midiParts.Items.Count<2)throw new Exception("MIDI画面の読込に失敗");}
 List<MidiMotorAssignment> midiRoutes=new List<MidiMotorAssignment>();bool useMidiRoutes=true;Button routingButton=new Button();
 ComboBox midiParts=new ComboBox();Label midiInfo=new Label(),tempoUnit=new Label();string midiPath;
 void OpenMidi(string path){var loaded=MidiSong.Load(path);Stop();loadedAudio=null;pulse.Enabled=true;range.Enabled=true;duty.Enabled=true;tempo.Enabled=true;midiParts.Enabled=true;midi=loaded;midiRoutes=MidiMotorAssignment.Defaults(midi,Pad.FourMotors);routingButton.Enabled=true;midiPath=path;songs.SelectedIndex=-1;editor.ReadOnly=true;tempo.Value=100;tempoUnit.Text="%";pulse.Checked=false;midiParts.Items.Clear();foreach(var part in midi.Parts)midiParts.Items.Add(part);midiParts.SelectedIndex=0;}
 void MidiPartChanged(){if(midi==null||midiParts.SelectedIndex<0)return;Stop();midiSlices=midi.Build((MidiPart)midiParts.SelectedItem);midiInfo.Text="MIDI · "+midi.Duration.ToString("F1")+"秒";editor.Text=Path.GetFileName(midiPath)+Environment.NewLine+(useMidiRoutes?"音声は全パートを再生。「パート別設定」で各パートの担当モーターを選べます。":"音声は全パートを再生。選んだパートの高い音に合わせて振動します。")+Environment.NewLine+"テンポ欄は再生速度（100 = 元の速度）。MIDIのテンポ変更を反映します。";}
 void TextMode(){Stop();loadedAudio=null;pulse.Enabled=true;range.Enabled=true;duty.Enabled=true;tempo.Enabled=true;midiParts.Enabled=true;midi=null;midiSlices=null;midiRoutes.Clear();routingButton.Enabled=false;midiParts.Items.Clear();editor.ReadOnly=false;tempoUnit.Text="BPM";midiInfo.Text="テキスト楽譜";}
 void PlayMidi(){Stop();if(midiSlices==null||midiSlices.Count==0){status.Text="このパートに演奏する音がありません";return;}
  try{Pad.Refresh(devices.SelectedIndex);if(!Pad.Available(devices.SelectedIndex)){status.Text="パッドが未接続です";return;}if(!Pad.FourMotors&&((!useMidiRoutes&&motor.SelectedIndex>=3)||(useMidiRoutes&&midiRoutes.Exists(a=>a.Motor>=2)))){status.Text="パート別設定のトリガーを左右に変更";return;}
   int device=devices.SelectedIndex,mode=motor.SelectedIndex,strength=(int)(60000*power.Value/100.0),divisor=1<<range.SelectedIndex;bool usePulse=pulse.Checked;double fraction=(double)duty.Value/100;
   if(useMidiRoutes){double speed=(double)tempo.Value/100;var mixer=new MidiMotorMixer(midi,midiRoutes,strength,usePulse,divisor,fraction,speed,v=>{
    if(!Pad.Send(device,v[0],v[1],v[2],v[3]))throw new Exception("モーターへの送信に失敗しました。接続を確認してください。");
   });midiPlayback=new MidiPlayback(midi,midiSlices,midiSound.Checked,mixer,speed,(double)syncOffset.Value/1000);}
   else midiPlayback=new MidiPlayback(midi,midiSlices,midiSound.Checked,(slice,remaining)=>{
    if(slice==null||slice.Pitch<0){PulseDriver.Stop();return;}
    int level=(int)(strength*slice.Velocity/127.0);int[] v=MotorLevels.Route(mode,level,level,level,level);
    bool ok=usePulse?PulseDriver.Start(device,v,MidiSong.Frequency(slice.Pitch,divisor),fraction,remaining):Pad.Send(device,v[0],v[1],v[2],v[3]);
    if(!ok)throw new Exception("振動を送信できません。接続を確認してください。");
   },(double)tempo.Value/100,(double)syncOffset.Value/1000);
   midiPlaying=true;midiPlayback.Start();play.Text="MIDI演奏中…";pauseMidi.Enabled=true;status.Text=midiSound.Checked?"MIDI音声＋振動を同期再生":"MIDI振動のみ";
  }catch(Exception ex){Stop();MessageBox.Show(ex.Message);}}
 void MidiTick(){if(midiPlayback==null)return;string error=midiPlayback.Error;if(error!=""){Stop();status.Text=error;return;}if(midiPlayback.Complete){Stop();status.Text="MIDIの再生が終了しました";return;}double t=midiPlayback.Position;int p=midiPlayback.Pitch;now.Text=t.ToString("F1")+"秒 / "+(p<0?"休符":MidiSong.NoteName(p));progress.Value=Math.Min(100,(int)(100*t/midi.Duration));}
 ComboBox range=new ComboBox(), backend=new ComboBox(), devices=new ComboBox(), songs=new ComboBox(), motor=new ComboBox(), tuneNote=new ComboBox();
 CheckBox pulse=new CheckBox(); NumericUpDown duty=new NumericUpDown();
 NumericUpDown tempo=new NumericUpDown(), left=new NumericUpDown(),right=new NumericUpDown(), lt=new NumericUpDown(), rt=new NumericUpDown();
 TrackBar power=new TrackBar(); TextBox editor=new TextBox(); Label status=new Label(), now=new Label(), pulseStats=new Label(); ProgressBar progress=new ProgressBar();
 Button play=new Button(); Button[] keys=new Button[8]; System.Windows.Forms.Timer clock=new System.Windows.Forms.Timer();
 int[] lmap={9000,14000,20000,25000,32000,39000,47000,55000},rmap={11000,16000,22000,28000,35000,42000,51000,60000};
 int[] ltmap={8000,14000,21000,28000,36000,44000,53000,63000}, rtmap={8000,14000,21000,28000,36000,44000,53000,63000};
 string config=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"RumblePiano","calibration.txt");
 List<Note> sequence; int index=-1,active=-1; bool playing; DateTime start,manualEnd; double elapsedBeats; bool loading;
 readonly string[] presets={"C4 C4 G4 G4 A4 A4 G4:2 F4 F4 E4 E4 D4 D4 C4:2", "E4 E4 F4 G4 G4 F4 E4 D4 C4 C4 D4 E4 E4:1.5 D4:0.5 D4:2", "C4 D4 E4 F4 G4 A4 B4 C5 C5 B4 A4 G4 F4 E4 D4 C4"};
 public Piano(){
  Text="Rumble Piano 4.3 · パート別モーター / MIDI同期"; ClientSize=new Size(900,925); MinimumSize=new Size(920,965); BackColor=Color.FromArgb(18,23,34); ForeColor=Color.White; Font=new Font("Yu Gothic UI",10); KeyPreview=true;
  var title=LabelAt("RUMBLE / PIANO",24,18,650,40);title.Font=new Font("Segoe UI",23,FontStyle.Bold);
  LabelAt("ゲームパッドを、小さな楽器に。",26,62,460,30); backend.SetBounds(510,62,360,30); backend.DropDownStyle=ComboBoxStyle.DropDownList; backend.Items.AddRange(new object[]{"4モーター / トリガー対応（WGI）","2モーター / 従来方式（XInput）"}); backend.SelectedIndex=0; Pad.FourMotors=true; Controls.Add(backend); backend.SelectedIndexChanged+=(s,e)=>{Stop();Pad.FourMotors=backend.SelectedIndex==0;Check();};
  LabelAt("01  接続",26,105,100,28); devices.SetBounds(140,102,230,30);devices.DropDownStyle=ComboBoxStyle.DropDownList;for(int i=0;i<4;i++)devices.Items.Add("パッド "+(i+1));devices.SelectedIndex=0; Controls.Add(devices);devices.SelectedIndexChanged+=(s,e)=>{Stop();Check();};
  var scan=ButtonAt("接続を確認",390,100,140,34);scan.Click+=(s,e)=>Check(); status.SetBounds(550,104,320,30);Controls.Add(status);
  LabelAt("02  演奏",26,156,100,30);songs.SetBounds(140,153,230,30);songs.DropDownStyle=ComboBoxStyle.DropDownList;songs.Items.AddRange(new object[]{"きらきら星","歓喜の歌","音階"});Controls.Add(songs);songs.SelectedIndexChanged+=(s,e)=>{if(songs.SelectedIndex<0)return;TextMode();editor.Text=presets[songs.SelectedIndex];};
  LabelAt("テンポ",390,156,60,30);tempo.SetBounds(454,153,75,30);tempo.Minimum=30;tempo.Maximum=240;tempo.Value=100;Controls.Add(tempo);tempo.ValueChanged+=(s,e)=>{if(playing||midiPlaying)Stop();};tempoUnit=LabelAt("BPM",535,156,45,25);
  LabelAt("強さ",600,156,50,25);power.SetBounds(650,147,210,44);power.Minimum=0;power.Maximum=100;power.Value=65;power.TickFrequency=25;Controls.Add(power);power.ValueChanged+=(s,e)=>{if(midiPlaying)Stop();};
  editor.SetBounds(26,200,845,105);editor.Multiline=true;editor.ScrollBars=ScrollBars.Vertical;editor.BackColor=Color.FromArgb(29,37,52);editor.ForeColor=Color.White;editor.Font=new Font("Consolas",13);Controls.Add(editor);
  midiOpen=ButtonAt("MIDIを開く",26,310,120,30);audioOpen=ButtonAt("音声を開く",156,310,120,30);audioOpen.Click+=(s,e)=>OpenAudio();midiOpen.Click+=(s,e)=>{Stop();using(var d=new OpenFileDialog{Filter="MIDIファイル|*.mid;*.midi"})if(d.ShowDialog()==DialogResult.OK)try{OpenMidi(d.FileName);}catch(Exception ex){MessageBox.Show(ex.Message,"MIDIを読み込めません");}};midiParts.SetBounds(290,310,270,30);midiParts.DropDownStyle=ComboBoxStyle.DropDownList;Controls.Add(midiParts);midiParts.SelectedIndexChanged+=(s,e)=>MidiPartChanged();routingButton=ButtonAt("パート別設定",570,310,145,30);routingButton.Enabled=false;routingButton.Click+=(s,e)=>{if(midi==null)return;Stop();using(var dialog=new MidiRoutingDialog(midi,midiRoutes,useMidiRoutes,Pad.FourMotors)){if(dialog.ShowDialog(this)==DialogResult.OK){useMidiRoutes=dialog.UseRouting;midiRoutes=dialog.Result;MidiPartChanged();}}};midiInfo=LabelAt("C4:2 = 2拍",730,313,140,26);
  play=ButtonAt("▶  演奏",26,350,155,42);play.Click+=(s,e)=>Play();ButtonAt("■  停止 / Esc",195,350,155,42).Click+=(s,e)=>Stop();
  ButtonAt("読込",370,350,85,42).Click+=(s,e)=>{using(var d=new OpenFileDialog{Filter="楽譜テキスト|*.txt|すべて|*.*"})if(d.ShowDialog()==DialogResult.OK){try{string t=File.ReadAllText(d.FileName);Score.Parse(t);TextMode();editor.Text=t;}catch(Exception ex){MessageBox.Show(ex.Message);}}};
  ButtonAt("楽譜を保存",465,350,125,42).Click+=(s,e)=>{if(midi!=null||loadedAudio!=null){MessageBox.Show("MIDIの書き出しには未対応です。内蔵曲を選ぶとテキスト楽譜へ戻ります。");return;}using(var d=new SaveFileDialog{Filter="楽譜テキスト|*.txt",FileName="score.txt"})if(d.ShowDialog()==DialogResult.OK)try{File.WriteAllText(d.FileName,editor.Text);}catch(Exception ex){MessageBox.Show(ex.Message);}};
  now.SetBounds(615,355,250,34);now.Font=new Font("Segoe UI",15,FontStyle.Bold);Controls.Add(now); progress.SetBounds(26,405,845,7);Controls.Add(progress);
  string[] jp={"ド","レ","ミ","ファ","ソ","ラ","シ","ド↑"}; for(int i=0;i<8;i++){int p=i;keys[i]=ButtonAt(jp[i]+"\n"+Score.Names[i]+" · "+"ASDFGHJK"[i],26+i*106,435,100,80);keys[i].MouseDown+=(s,e)=>Manual(p);keys[i].MouseUp+=(s,e)=>StopManual();keys[i].MouseCaptureChanged+=(s,e)=>{if(!keys[p].Capture)StopManual();};}
  LabelAt("03  連続振動用の強さ調整（パルス時は全音共通の強さ）",26,537,830,30);
  tuneNote.SetBounds(26,575,100,30);tuneNote.DropDownStyle=ComboBoxStyle.DropDownList;tuneNote.Items.AddRange(Score.Names);Controls.Add(tuneNote);tuneNote.SelectedIndexChanged+=(s,e)=>LoadTune();
  LabelAt("左",140,578,25,25);left.SetBounds(170,575,100,30);left.Maximum=65535;Controls.Add(left);LabelAt("右",290,578,25,25);right.SetBounds(320,575,100,30);right.Maximum=65535;Controls.Add(right);
  left.ValueChanged+=(s,e)=>EditTune();right.ValueChanged+=(s,e)=>EditTune();ButtonAt("試聴（1秒）",440,572,135,36).Click+=(s,e)=>Manual(tuneNote.SelectedIndex);
  motor.SetBounds(595,575,270,30);motor.DropDownStyle=ComboBoxStyle.DropDownList;motor.Items.AddRange(new object[]{"左右のモーター","左のみ（低域）","右のみ（高域）","左右トリガーのみ","左トリガーのみ","右トリガーのみ","全4モーター"});motor.SelectedIndex=2;Controls.Add(motor);motor.SelectedIndexChanged+=(s,e)=>Stop();
  LabelAt("左トリガー",26,624,110,25); lt.SetBounds(140,620,110,30); lt.Maximum=65535; Controls.Add(lt); LabelAt("右トリガー",280,624,110,25); rt.SetBounds(390,620,110,30);rt.Maximum=65535;Controls.Add(rt);lt.ValueChanged+=(s,e)=>EditTune();rt.ValueChanged+=(s,e)=>EditTune(); range.SetBounds(540,620,330,30);range.DropDownStyle=ComboBoxStyle.DropDownList;range.Items.AddRange(new object[]{"原音域（実験）","1オクターブ下","2オクターブ下","3オクターブ下","4オクターブ下"});range.SelectedIndex=2;Controls.Add(range);range.SelectedIndexChanged+=(s,e)=>Stop();
  ButtonAt("調整値を保存",26,675,165,36).Click+=(s,e)=>SaveTune(); ButtonAt("初期値に戻す",205,675,165,36).Click+=(s,e)=>{lmap=new int[]{9000,14000,20000,25000,32000,39000,47000,55000};rmap=new int[]{11000,16000,22000,28000,35000,42000,51000,60000};ltmap=new int[]{8000,14000,21000,28000,36000,44000,53000,63000};rtmap=(int[])ltmap.Clone();LoadTune();};
  pulse.Text="パルス変調（実験）";pulse.Checked=true;pulse.SetBounds(410,680,215,30);Controls.Add(pulse);pulse.CheckedChanged+=(s,e)=>Stop();LabelAt("ON比率 %",640,683,100,25);duty.SetBounds(755,680,110,30);duty.Minimum=10;duty.Maximum=90;duty.Value=50;Controls.Add(duty);duty.ValueChanged+=(s,e)=>Stop();
  LabelAt("4モーター対応パッド用 · USB接続推奨（未対応機種は本体振動に混合される場合があります）\nパルスは指定周期でON/OFFする実験機能。実際の音程・応答速度はパッドに依存します。\n鍵盤は1秒で自動停止。演奏中も Esc ですぐに停止できます。",26,748,840,90);
  var pulseTest=ButtonAt("5Hzで確認（2秒）",26,712,180,28);pulseTest.Click+=(s,e)=>{Stop();Pad.Refresh(devices.SelectedIndex);if(!Pad.Available(devices.SelectedIndex)){status.Text="パッドが未接続です";return;}if(!Pad.FourMotors&&motor.SelectedIndex>=3){status.Text="トリガーは4モーター方式を選択";return;}try{int v=(int)(60000*power.Value/100.0);if(PulseDriver.Start(devices.SelectedIndex,MotorLevels.Route(motor.SelectedIndex,v,v,v,v),5,.5,2))status.Text="5Hz: 0.1秒ON / 0.1秒OFF";else status.Text="振動を送信できません";}catch(Exception ex){Stop();status.Text=ex.Message;}};
  pulseStats=LabelAt("",215,714,655,24);pulseStats.Font=new Font("Yu Gothic UI",9);
  midiSound.Text="MIDIの音を鳴らす（全パート）";midiSound.Checked=true;midiSound.SetBounds(26,844,320,30);Controls.Add(midiSound);midiSound.CheckedChanged+=(s,e)=>Stop();
  pauseMidi=ButtonAt("一時停止",360,842,115,34);pauseMidi.Enabled=false;pauseMidi.Click+=(s,e)=>{try{if(midiPlayback==null)return;midiPlayback.TogglePause();pauseMidi.Text=midiPlayback.Paused?"再開":"一時停止";play.Text=midiPlayback.Paused?"MIDI一時停止中":"MIDI演奏中…";}catch(Exception ex){Stop();status.Text=ex.Message;}};
  LabelAt("振動の遅延 ms",490,847,125,26);syncOffset.SetBounds(620,843,105,30);syncOffset.Minimum=-500;syncOffset.Maximum=500;syncOffset.Increment=10;syncOffset.Value=130;Controls.Add(syncOffset);syncOffset.ValueChanged+=(s,e)=>Stop();
  LabelAt("＋で振動を遅く、−で早く。音はWindowsのMIDI音源から再生します。",26,885,840,28);
  ReadTune();tuneNote.SelectedIndex=0;songs.SelectedIndex=0;clock.Interval=10;clock.Tick+=(s,e)=>Tick();clock.Start();Check();
  KeyDown+=(s,e)=>{if(e.KeyCode==Keys.Escape){Stop();e.Handled=true;return;}if(editor.Focused||midiParts.Focused||devices.Focused||songs.Focused||tempo.ContainsFocus||left.ContainsFocus||right.ContainsFocus||lt.ContainsFocus||rt.ContainsFocus||duty.ContainsFocus||syncOffset.ContainsFocus||midiSound.Focused||range.Focused||backend.Focused||motor.Focused||tuneNote.Focused)return;int p="ASDFGHJK".IndexOf((char)e.KeyCode);if(p>=0){if(active!=p)Manual(p);e.Handled=true;}};
  KeyUp+=(s,e)=>{if("ASDFGHJK".IndexOf((char)e.KeyCode)>=0)StopManual();};Deactivate+=(s,e)=>Stop();FormClosing+=(s,e)=>{Stop();clock.Stop();};
 }
 Label LabelAt(string t,int x,int y,int w,int h){var a=new Label{Text=t};a.SetBounds(x,y,w,h);Controls.Add(a);return a;}
 Button ButtonAt(string t,int x,int y,int w,int h){var b=new Button{Text=t,FlatStyle=FlatStyle.Flat,BackColor=Color.FromArgb(37,51,69),ForeColor=Color.White};b.FlatAppearance.BorderColor=Color.FromArgb(67,85,110);b.SetBounds(x,y,w,h);Controls.Add(b);return b;}
 void Check(){Stop();try{Pad.Refresh(devices.SelectedIndex);status.Text=Pad.Available(devices.SelectedIndex)?"● 接続済み（トリガー搭載は未判定）":"○ 未接続 · パッドのボタンを押してください";}catch(Exception ex){status.Text="接続機能を利用できません";MessageBox.Show(ex.Message);}}
 bool Output(int p){
  if(p<0){PulseDriver.Stop();return true;}
  if(p>=0 && !Pad.FourMotors && motor.SelectedIndex>=3){Stop();status.Text="トリガーは4モーター方式を選択";return false;}
  int[] v=new int[4];if(p>=0){double g=power.Value/100.0;v=MotorLevels.Route(motor.SelectedIndex,(int)(lmap[p]*g),(int)(rmap[p]*g),(int)(ltmap[p]*g),(int)(rtmap[p]*g));}
  bool ok;
  if(pulse.Checked){int strength=(int)(60000*power.Value/100.0);v=MotorLevels.Route(motor.SelectedIndex,strength,strength,strength,strength);double seconds=playing?sequence[index].Beats*60/(double)tempo.Value:1;ok=PulseDriver.Start(devices.SelectedIndex,v,PulseDriver.Frequency(p,1<<range.SelectedIndex),(double)duty.Value/100,seconds);}
  else ok=Pad.Send(devices.SelectedIndex,v[0],v[1],v[2],v[3]);
  if(!ok){Stop();status.Text="接続を確認してください";}return ok;
 }
 void Highlight(int p){active=p;now.Text=p<0?"—":Score.Names[p]+(pulse.Checked?" / "+PulseDriver.Frequency(p,1<<range.SelectedIndex).ToString("F1")+" Hz":"");for(int i=0;i<8;i++)keys[i].BackColor=i==p?Color.FromArgb(26,132,116):Color.FromArgb(37,51,69);}
 void Stop(){audioPlaying=false;midiPlaying=false;if(midiPlayback!=null){midiPlayback.Dispose();midiPlayback=null;}pauseMidi.Text="一時停止";pauseMidi.Enabled=false;playing=false;sequence=null;index=-1;manualEnd=DateTime.MinValue;PulseDriver.Stop();Highlight(-1);play.Text="▶  演奏";progress.Value=0;}
 void StopManual(){if(!playing&&!midiPlaying&&!audioPlaying){PulseDriver.Stop();Highlight(-1);manualEnd=DateTime.MinValue;}}
 void Manual(int p){if(audioBusy)return;if(p<0)return;Stop();try{Pad.Refresh(devices.SelectedIndex);if(Output(p)){Highlight(p);manualEnd=DateTime.UtcNow.AddSeconds(1);}}catch(Exception ex){Stop();MessageBox.Show(ex.Message);}}
 void Play(){if(audioBusy)return;if(loadedAudio!=null){PlayAudio();return;}if(midi!=null){PlayMidi();return;}Stop();try{sequence=Score.Parse(editor.Text);Pad.Refresh(devices.SelectedIndex);if(!Pad.Available(devices.SelectedIndex)){status.Text="パッドが未接続です";return;}playing=true;index=0;elapsedBeats=0;start=DateTime.UtcNow;play.Text="演奏中…";Output(sequence[0].Pitch);if(playing)Highlight(sequence[0].Pitch);}catch(Exception ex){Stop();MessageBox.Show(ex.Message,"楽譜を確認");}}
 void Tick(){pulseStats.Text=PulseDriver.Diagnostics;if(PulseDriver.Error!=""){string error=PulseDriver.Error;PulseDriver.Error="";Stop();status.Text=error;return;}if(audioPlaying){AudioTick();return;}if(midiPlaying){MidiTick();return;}if(!playing){if(manualEnd!=DateTime.MinValue&&DateTime.UtcNow>=manualEnd)StopManual();return;}double b=(DateTime.UtcNow-start).TotalMinutes*(double)tempo.Value;while(index<sequence.Count&&b>=elapsedBeats+sequence[index].Beats){elapsedBeats+=sequence[index].Beats;index++;if(index>=sequence.Count){Stop();return;}if(!Output(sequence[index].Pitch))return;Highlight(sequence[index].Pitch);}if(b-elapsedBeats>sequence[index].Beats*0.88)Output(-1);progress.Value=Math.Min(100,(int)(100.0*(index+1)/sequence.Count));}
 void LoadTune(){if(tuneNote.SelectedIndex<0)return;loading=true;left.Value=lmap[tuneNote.SelectedIndex];right.Value=rmap[tuneNote.SelectedIndex];lt.Value=ltmap[tuneNote.SelectedIndex];rt.Value=rtmap[tuneNote.SelectedIndex];loading=false;}
 void EditTune(){if(loading||tuneNote.SelectedIndex<0)return;lmap[tuneNote.SelectedIndex]=(int)left.Value;rmap[tuneNote.SelectedIndex]=(int)right.Value;ltmap[tuneNote.SelectedIndex]=(int)lt.Value;rtmap[tuneNote.SelectedIndex]=(int)rt.Value;}
 void SaveTune(){try{Directory.CreateDirectory(Path.GetDirectoryName(config));string[] rows=new string[8];for(int i=0;i<8;i++)rows[i]=lmap[i]+","+rmap[i]+","+ltmap[i]+","+rtmap[i];File.WriteAllLines(config,rows);status.Text="調整値を保存しました";}catch(Exception ex){MessageBox.Show(ex.Message);}}
 void ReadTune(){try{if(!File.Exists(config))return;var rows=File.ReadAllLines(config);if(rows.Length!=8)return;int[] l=new int[8],r=new int[8],a=(int[])ltmap.Clone(),b=(int[])rtmap.Clone();for(int i=0;i<8;i++){var p=rows[i].Split(',');if(p.Length!=2&&p.Length!=4)return;l[i]=int.Parse(p[0]);r[i]=int.Parse(p[1]);if(p.Length==4){a[i]=int.Parse(p[2]);b[i]=int.Parse(p[3]);}foreach(int v in new[]{l[i],r[i],a[i],b[i]})if(v<0||v>65535)return;}lmap=l;rmap=r;ltmap=a;rtmap=b;}catch{}}
}
static class MotorLevels {
 public static int[] Route(int mode,int l,int r,int lt,int rt){return new[]{mode==0||mode==1||mode==6?l:0,mode==0||mode==2||mode==6?r:0,mode==3||mode==4||mode==6?lt:0,mode==3||mode==5||mode==6?rt:0};}
}
static class Tests {
 public static void Extra(){int[][] expected={new[]{11,22,0,0},new[]{11,0,0,0},new[]{0,22,0,0},new[]{0,0,33,44},new[]{0,0,33,0},new[]{0,0,0,44},new[]{11,22,33,44}};for(int m=0;m<7;m++){int[] v=MotorLevels.Route(m,11,22,33,44);for(int i=0;i<4;i++)if(v[i]!=expected[m][i])throw new Exception("routing");}if(Math.Abs(PulseDriver.Frequency(7,4)/PulseDriver.Frequency(0,4)-2)>0.000001)throw new Exception("octave");if(Math.Abs(PulseDriver.Frequency(0,4)-65.4064)>0.001)throw new Exception("frequency");if(!PulseDriver.Gate(0.001,100,0.5)||PulseDriver.Gate(0.006,100,0.5)||!PulseDriver.Gate(0.011,100,0.5))throw new Exception("pulse duty");}
 public static void Run(){if(Score.Parse("C4:2 R:0.5 ド↑").Count!=3)throw new Exception("parse");foreach(string s in new[]{"","X4","C4:0","C4:NaN","C4:Infinity","C4:1:2"}){bool rejected=false;try{Score.Parse(s);}catch{rejected=true;}if(!rejected)throw new Exception("accepted "+s);}Extra();PulseTiming.Tests();MidiTests.Run();MidiPlaybackTests.Run();MidiMotorRoutingTests.Run();File.WriteAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"test-result.txt"),"PASS: score parser, durations, rests, invalid input; pulse frequency, duty cycle, four-motor routing");}
}
