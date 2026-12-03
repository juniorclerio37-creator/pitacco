"""Build the Android notification sound using the same approved assets as Windows."""
from pathlib import Path
import subprocess, wave, tempfile
root=Path('web/mobile-order-audio')
bell=root/'bell.wav'
voice=root/'voice.ogg'
assert bell.is_file() and voice.is_file(), 'Restore approved mobile audio first'
out=Path('pedidos/android-app/app/src/main/res/raw/merchant_order_alert.wav')
out.parent.mkdir(parents=True,exist_ok=True)
with tempfile.TemporaryDirectory() as d:
    chunks=[]
    for index,source in enumerate([bell,voice]):
        pcm=Path(d)/f'{index}.wav'
        subprocess.run(['ffmpeg','-v','error','-y','-i',str(source),'-ar','24000','-ac','1','-c:a','pcm_s16le',str(pcm)],check=True)
        with wave.open(str(pcm),'rb') as w:
            assert w.getnchannels()==1 and w.getsampwidth()==2 and w.getframerate()==24000
            assert w.getnframes()>0
            chunks.append(w.readframes(w.getnframes()))
    audio=b''.join(chunks)
    assert 24000*2<len(audio)<24000*2*20
    with wave.open(str(out),'wb') as w:
        w.setparams((1,2,24000,0,'NONE','not compressed'))
        w.writeframes(audio)
print('Native merchant alert generated from approved bell and voice.')
