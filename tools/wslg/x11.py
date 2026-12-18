"""WSLg の X11 で、ZiVRA の窓（名前に "zivra" を含む、表示中の窓。大文字と小文字は区別しない）を操作する。

使い方（DISPLAY=:0 が要る）::

    DISPLAY=:0 python3 tools/wslg/x11.py <命令> [引数]

命令:
    info            窓の ID・幅・高さ・x・y を表示する。
    shot <png>      窓の中身を PNG に保存する。
    click <x> <y>   窓内の座標へ、XTest でポインタを動かして左クリックする。
    move <x> <y>    窓内の座標へ、XTest でポインタを動かすだけ（押さない）。
    key <keysym> [ctrl|shift|alt ...]
                    XTest でキーを押して離す。修飾キーは先に押し、後で離す。
                    keysym は X の名前（F11・b・minus・comma・Escape など）。
                    Shift の段の文字（plus など）は、shift を付けて送る（例: key plus shift）。
    sclick <x> <y>  窓へ、合成したクリック（移動・押す・離す）を直接送る。
    raise           窓を最前面へ出す。
    lower           窓を最背面へ下げる。
    close           WM_DELETE_WINDOW を送り、窓を閉じる。
    resize <w> <h>  窓の大きさを変える。

注意:
    WSLg では XTest の click が効かない。クリックは sclick を使う。
    move・key は XTest で送る。WSLg で効くかは、窓で確かめる。
    libX11.so.6 と libXtst.so.6 が要る。
"""
import ctypes as C, sys, time, struct, zlib
X = C.CDLL("libX11.so.6"); T = C.CDLL("libXtst.so.6")
X.XOpenDisplay.restype = C.c_void_p; X.XOpenDisplay.argtypes=[C.c_char_p]
X.XDefaultRootWindow.restype = C.c_ulong; X.XDefaultRootWindow.argtypes=[C.c_void_p]
X.XQueryTree.argtypes=[C.c_void_p,C.c_ulong,C.POINTER(C.c_ulong),C.POINTER(C.c_ulong),C.POINTER(C.POINTER(C.c_ulong)),C.POINTER(C.c_uint)]
X.XFetchName.argtypes=[C.c_void_p,C.c_ulong,C.POINTER(C.c_char_p)]
X.XGetImage.restype=C.c_void_p; X.XGetImage.argtypes=[C.c_void_p,C.c_ulong,C.c_int,C.c_int,C.c_uint,C.c_uint,C.c_ulong,C.c_int]
X.XGetPixel.restype=C.c_ulong; X.XGetPixel.argtypes=[C.c_void_p,C.c_int,C.c_int]
X.XFlush.argtypes=[C.c_void_p]; X.XSync.argtypes=[C.c_void_p,C.c_int]
X.XInternAtom.restype=C.c_ulong; X.XInternAtom.argtypes=[C.c_void_p,C.c_char_p,C.c_int]
X.XSendEvent.argtypes=[C.c_void_p,C.c_ulong,C.c_int,C.c_long,C.c_void_p]
X.XRaiseWindow.argtypes=[C.c_void_p,C.c_ulong]; X.XLowerWindow.argtypes=[C.c_void_p,C.c_ulong]
X.XTranslateCoordinates.argtypes=[C.c_void_p,C.c_ulong,C.c_ulong,C.c_int,C.c_int,C.POINTER(C.c_int),C.POINTER(C.c_int),C.POINTER(C.c_ulong)]
class Attr(C.Structure):
    _fields_=[("x",C.c_int),("y",C.c_int),("width",C.c_int),("height",C.c_int),("border_width",C.c_int),("depth",C.c_int),("visual",C.c_void_p),("root",C.c_ulong),("cls",C.c_int),("bit_gravity",C.c_int),("win_gravity",C.c_int),("backing_store",C.c_int),("backing_planes",C.c_ulong),("backing_pixel",C.c_ulong),("save_under",C.c_int),("colormap",C.c_ulong),("map_installed",C.c_int),("map_state",C.c_int),("all_event_masks",C.c_long),("your_event_mask",C.c_long),("do_not_propagate_mask",C.c_long),("override_redirect",C.c_int),("screen",C.c_void_p)]
X.XGetWindowAttributes.argtypes=[C.c_void_p,C.c_ulong,C.POINTER(Attr)]
T.XTestFakeMotionEvent.argtypes=[C.c_void_p,C.c_int,C.c_int,C.c_int,C.c_ulong]
T.XTestFakeButtonEvent.argtypes=[C.c_void_p,C.c_uint,C.c_int,C.c_ulong]
T.XTestFakeKeyEvent.argtypes=[C.c_void_p,C.c_uint,C.c_int,C.c_ulong]
X.XStringToKeysym.restype=C.c_ulong; X.XStringToKeysym.argtypes=[C.c_char_p]
X.XKeysymToKeycode.restype=C.c_ubyte; X.XKeysymToKeycode.argtypes=[C.c_void_p,C.c_ulong]
MODIFIERS={"ctrl":b"Control_L","shift":b"Shift_L","alt":b"Alt_L"}
d = X.XOpenDisplay(None); root = X.XDefaultRootWindow(d)
def walk(w, out):
    r=C.c_ulong(); p=C.c_ulong(); ch=C.POINTER(C.c_ulong)(); n=C.c_uint()
    if X.XQueryTree(d,w,C.byref(r),C.byref(p),C.byref(ch),C.byref(n)):
        for i in range(n.value):
            c=ch[i]; nm=C.c_char_p()
            if X.XFetchName(d,c,C.byref(nm)) and nm.value: out.append((c,nm.value.decode("utf-8","replace")))
            walk(c,out)
def find():
    o=[]; walk(root,o)
    for w,n in o:
        a=Attr(); X.XGetWindowAttributes(d,w,C.byref(a))
        if "zivra" in n.lower() and a.map_state==2: return w,a
    sys.exit("ZiVRA window not found: %r" % o)
def png(path,w,h,rows):
    def ck(t,b): return struct.pack(">I",len(b))+t+b+struct.pack(">I",zlib.crc32(t+b)&0xffffffff)
    raw=b"".join(b"\0"+r for r in rows)
    open(path,"wb").write(b"\x89PNG\r\n\x1a\n"+ck(b"IHDR",struct.pack(">IIBBBBB",w,h,8,2,0,0,0))+ck(b"IDAT",zlib.compress(raw,1))+ck(b"IEND",b""))
cmd=sys.argv[1]; w,a=find()
if cmd=="info": print(w,a.width,a.height,a.x,a.y)
elif cmd=="shot":
    img=X.XGetImage(d,w,0,0,a.width,a.height,0xffffffff,2)
    if not img: sys.exit("XGetImage failed")
    # XImage: width,height,xoffset,format,data(ptr)... read via struct offsets
    class XI(C.Structure): _fields_=[("width",C.c_int),("height",C.c_int),("xoffset",C.c_int),("format",C.c_int),("data",C.POINTER(C.c_ubyte)),("byte_order",C.c_int),("bitmap_unit",C.c_int),("bitmap_bit_order",C.c_int),("bitmap_pad",C.c_int),("depth",C.c_int),("bytes_per_line",C.c_int),("bits_per_pixel",C.c_int)]
    xi=C.cast(img,C.POINTER(XI)).contents; bpl=xi.bytes_per_line
    buf=C.string_at(xi.data,bpl*xi.height); rows=[]
    for y in range(xi.height):
        r=buf[y*bpl:y*bpl+4*xi.width]; row=bytearray(3*xi.width)
        row[0::3]=r[2::4]; row[1::3]=r[1::4]; row[2::3]=r[0::4]; rows.append(bytes(row))
    png(sys.argv[2],xi.width,xi.height,rows); print("saved",sys.argv[2],xi.width,xi.height)
elif cmd=="click":
    x,y=int(sys.argv[2]),int(sys.argv[3]); rx=C.c_int(); ry=C.c_int(); ch=C.c_ulong()
    X.XTranslateCoordinates(d,w,root,x,y,C.byref(rx),C.byref(ry),C.byref(ch))
    T.XTestFakeMotionEvent(d,-1,rx.value,ry.value,0); X.XSync(d,0); time.sleep(0.15)
    T.XTestFakeButtonEvent(d,1,1,0); X.XSync(d,0); time.sleep(0.08)
    T.XTestFakeButtonEvent(d,1,0,0); X.XSync(d,0); print("clicked",x,y,"root",rx.value,ry.value)
elif cmd=="move":
    x,y=int(sys.argv[2]),int(sys.argv[3]); rx=C.c_int(); ry=C.c_int(); ch=C.c_ulong()
    X.XTranslateCoordinates(d,w,root,x,y,C.byref(rx),C.byref(ry),C.byref(ch))
    T.XTestFakeMotionEvent(d,-1,rx.value,ry.value,0); X.XSync(d,0); print("moved",x,y,"root",rx.value,ry.value)
elif cmd=="key":
    def code(name):
        ks=X.XStringToKeysym(name)
        if ks==0: sys.exit("unknown keysym: %s" % name.decode())
        kc=X.XKeysymToKeycode(d,ks)
        if kc==0: sys.exit("no keycode for keysym: %s" % name.decode())
        return kc
    mods=[]
    for m in sys.argv[3:]:
        if m not in MODIFIERS: sys.exit("unknown modifier: %s (ctrl|shift|alt)" % m)
        mods.append(code(MODIFIERS[m]))
    kc=code(sys.argv[2].encode())
    pressed=[]
    try:
        for mc in mods: T.XTestFakeKeyEvent(d,mc,1,0); pressed.append(mc)
        T.XTestFakeKeyEvent(d,kc,1,0); X.XSync(d,0); time.sleep(0.05)
        T.XTestFakeKeyEvent(d,kc,0,0)
    finally:
        for mc in reversed(pressed): T.XTestFakeKeyEvent(d,mc,0,0)
        X.XSync(d,0)
    print("key",sys.argv[2],*sys.argv[3:])
elif cmd in("raise","lower"):
    (X.XRaiseWindow if cmd=="raise" else X.XLowerWindow)(d,w); X.XSync(d,0); print(cmd)
elif cmd=="close":
    ev=(C.c_long*24)(); # XClientMessageEvent: type,serial,send_event,display,window,message_type,format,data
    class CM(C.Structure): _fields_=[("type",C.c_int),("serial",C.c_ulong),("send_event",C.c_int),("display",C.c_void_p),("window",C.c_ulong),("message_type",C.c_ulong),("format",C.c_int),("l",C.c_long*5)]
    class EV(C.Union): _fields_=[("cm",CM),("pad",C.c_long*24)]
    e=EV(); e.cm.type=33; e.cm.window=w; e.cm.message_type=X.XInternAtom(d,b"WM_PROTOCOLS",0); e.cm.format=32
    e.cm.l[0]=X.XInternAtom(d,b"WM_DELETE_WINDOW",0); e.cm.l[1]=0
    X.XSendEvent(d,w,0,0,C.byref(e)); X.XSync(d,0); print("sent WM_DELETE_WINDOW")
if cmd=="sclick":
    x,y=int(sys.argv[2]),int(sys.argv[3])
    class BE(C.Structure): _fields_=[("type",C.c_int),("serial",C.c_ulong),("send_event",C.c_int),("display",C.c_void_p),("window",C.c_ulong),("root",C.c_ulong),("subwindow",C.c_ulong),("time",C.c_ulong),("x",C.c_int),("y",C.c_int),("x_root",C.c_int),("y_root",C.c_int),("state",C.c_uint),("button",C.c_uint),("same_screen",C.c_int)]
    class EV(C.Union): _fields_=[("b",BE),("pad",C.c_long*24)]
    def send(t,mask,btn,state):
        e=EV(); e.b.type=t; e.b.window=w; e.b.root=root; e.b.x=x; e.b.y=y; e.b.x_root=x; e.b.y_root=y; e.b.button=btn; e.b.state=state; e.b.same_screen=1
        X.XSendEvent(d,w,1,mask,C.byref(e)); X.XSync(d,0)
    send(6,1<<6,0,0); time.sleep(0.15)          # MotionNotify
    send(4,1<<2,1,0); time.sleep(0.08)          # ButtonPress
    send(5,1<<3,1,1<<8); print("sent click",x,y)  # ButtonRelease
if cmd=="resize":
    X.XResizeWindow.argtypes=[C.c_void_p,C.c_ulong,C.c_uint,C.c_uint]
    X.XResizeWindow(d,w,int(sys.argv[2]),int(sys.argv[3])); X.XSync(d,0); print("resized")
