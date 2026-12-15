// Distill Wanxiang RIME-LMDG gram (CC BY 4.0, amzxyz/RIME-LMDG)
// keys.bin (from gram_enumerate.c) into a compact
// mmap hash table for the keyboard extension.
//
// Filter: fragment length 3 (value>=13.5), 4 (>=17.4),
// 6 (>=17.5), 7 (all); length 5 dropped (values sit at the
// cap and the length-4 substrings carry the same signal);
// every character within the top-2500 by dictionary-weighted
// frequency (chars_ranked.txt from the base dictionary).
//
// File: 64-byte header + slotCount 4-byte slots.
// Slot bits: [0..11] value*100, [12..31] fingerprint20.
// Empty slot = 0 (fingerprint forced nonzero).
// Hash: FNV-1a 64 over the fragment UTF-8 bytes, splitmix64
// finalizer; index = h % slotCount, fingerprint = h >> 44.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
static int rank_[0x110000];
static int decode(const uint8_t* e,int el,uint32_t* out){
  int n=0,i=0;
  while(i<el){ uint8_t b=e[i];
    if(b<0x80){out[n++]=b;i++;}
    else if(b>=0xE0&&b<=0xEF){
      if(b==0xE0){out[n++]=0;i++;}
      else if(b==0xE1){out[n++]=((uint32_t)(e[i+1]-0x40))<<8;i+=2;}
      else{int nb=b&0x0F; uint32_t u=0; for(int j=0;j<nb;j++)u=(u<<7)|(e[i+1+j]&0x7F); out[n++]=u;i+=1+nb;}
    } else { out[n++]=(((uint32_t)(b-0x40))<<8)|e[i+1]; i+=2; }
  }
  return n;
}
static int toUtf8(const uint32_t* cps,int n,uint8_t* out){
  int o=0;
  for(int i=0;i<n;i++){uint32_t u=cps[i];
    if(u<0x80)out[o++]=u;
    else if(u<0x800){out[o++]=0xC0|(u>>6);out[o++]=0x80|(u&0x3F);}
    else if(u<0x10000){out[o++]=0xE0|(u>>12);out[o++]=0x80|((u>>6)&0x3F);out[o++]=0x80|(u&0x3F);}
    else{out[o++]=0xF0|(u>>18);out[o++]=0x80|((u>>12)&0x3F);out[o++]=0x80|((u>>6)&0x3F);out[o++]=0x80|(u&0x3F);}
  }
  return o;
}
static uint64_t hash64(const uint8_t* p,int n){
  uint64_t h=14695981039346656037ULL;
  for(int i=0;i<n;i++){h^=p[i];h*=1099511628211ULL;}
  h^=h>>30;h*=0xbf58476d1ce4e5b9ULL;h^=h>>27;h*=0x94d049bb133111ebULL;h^=h>>31;
  return h;
}
static int keep(int chars,double v,int maxrank){
  if(maxrank>2500)return 0;
  switch(chars){
    case 3:return v>=13.5; case 4:return v>=17.4;
    case 6:return v>=17.5; case 7:return 1;
    default:return 0;
  }
}
int main(int argc,char**argv){
  FILE* f=fopen("chars_ranked.txt","r"); int cp,r=0; double w; char ch[8];
  while(fscanf(f,"%d %lf %s",&cp,&w,ch)==3) rank_[cp]=++r;
  fclose(f);
  // pass 1: count
  uint64_t keys=0,cntLen[8]={0};
  for(int pass=0;pass<2;pass++){
    f=fopen("keys.bin","rb"); setvbuf(f,NULL,_IOFBF,1<<20);
    uint8_t hdr[2]; int32_t val; uint8_t enc[64]; uint32_t cps[16];
    static uint32_t* table=NULL; static uint64_t slots=0;
    if(pass==1){
      slots=(uint64_t)(keys/0.78)+1; if((slots&1)==0)slots++;
      table=calloc(slots,4);
      printf("keys=%llu slots=%llu fileMB=%.1f\n",(unsigned long long)keys,
        (unsigned long long)slots,(64+slots*4)/1048576.0);
    }
    uint64_t maxProbe=0,totalProbe=0,inserted=0;
    while(fread(hdr,1,2,f)==2){
      int chars=hdr[0],el=hdr[1];
      if(fread(&val,4,1,f)!=1||fread(enc,1,el,f)!=(size_t)el)break;
      int n=decode(enc,el,cps); if(n!=chars)continue;
      int maxrank=0;
      for(int i=0;i<n;i++){int rk=cps[i]<0x110000?rank_[cps[i]]:0;
        if(rk==0)rk=99999; if(rk>maxrank)maxrank=rk;}
      double v=val/10000.0;
      if(!keep(chars,v,maxrank))continue;
      if(pass==0){keys++;cntLen[chars]++;continue;}
      uint8_t utf8[64]; int ul=toUtf8(cps,n,utf8);
      uint64_t h=hash64(utf8,ul);
      uint32_t fp=(uint32_t)(h>>44); if(fp==0)fp=1;
      int32_t vv=(int32_t)(v*100+0.5); if(vv>4095)vv=4095;
      uint32_t slot=(fp<<12)|(uint32_t)vv;
      uint64_t idx=h%slots,probe=0;
      while(table[idx]!=0){
        if(table[idx]==slot)break; // duplicate key/value
        idx=(idx+1)%slots; probe++;
      }
      if(table[idx]==0){table[idx]=slot;inserted++;}
      totalProbe+=probe; if(probe>maxProbe)maxProbe=probe;
    }
    fclose(f);
    if(pass==0){for(int l=3;l<=7;l++)printf("len%d %llu\n",l,(unsigned long long)cntLen[l]);}
    else{
      printf("inserted=%llu avgProbe=%.2f maxProbe=%llu\n",
        (unsigned long long)inserted,(double)totalProbe/keys,(unsigned long long)maxProbe);
      FILE* o=fopen(argv[1],"wb");
      uint8_t header[64]={0};
      memcpy(header,"SPGRAM01",8);
      uint32_t ver=1; memcpy(header+8,&ver,4);
      memcpy(header+16,&slots,8); memcpy(header+24,&inserted,8);
      const char* attr="amzxyz/RIME-LMDG CC BY 4.0";
      memcpy(header+32,attr,strlen(attr));
      fwrite(header,1,64,o); fwrite(table,4,slots,o); fclose(o);
    }
  }
  return 0;
}
