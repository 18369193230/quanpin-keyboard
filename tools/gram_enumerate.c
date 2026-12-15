// Enumerate every fragment path in the Wanxiang RIME-LMDG
// .gram double-array (amzxyz, CC BY 4.0) into keys.bin:
// per key, uint8 charLen, uint8 encodedLen, int32 value
// (log-frequency * 10000), then the gram-encoded bytes.
//
// The double array shares suffix subtrees between parents
// with the same base, so scanning child labels from a node
// yields exactly the transitions exact lookup would follow:
// every root-to-leaf path is a key the upstream model
// attests, with the leaf value lookup returns for it.
// (Verified: 打起字来 17.4312 present, 打起自来 absent.)
// Lengths 3-7 only; ~60M keys, ~816MB dump, ~2 minutes.
//
// Usage: gram_enumerate wanxiang-lts-zh-hans.gram keys.bin
// Then:  build_gram_distill wanxiang-gram-v1.bin
// (needs chars_ranked.txt from gram_chars_ranked.py)
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
static const uint32_t *U; static uint32_t N;
static FILE *out; static uint8_t path[64];
static uint64_t cnt[16];
static inline uint32_t offset_of(uint32_t u){ return (u>>10) << ((u>>9)&1 ? 8 : 0); }
static void dfs(uint32_t pos,int depth,int chars,int remain){
  uint32_t u=U[pos];
  if(((u>>8)&1) && chars>=3 && chars<=7 && remain==0){
    int32_t val=(int32_t)(U[pos^offset_of(u)]&0x7fffffffu);
    uint8_t hdr[2]={(uint8_t)chars,(uint8_t)depth};
    fwrite(hdr,1,2,out); fwrite(&val,4,1,out); fwrite(path,1,depth,out);
    cnt[chars]++;
  }
  if(chars>=7 && remain==0) return;
  uint32_t base=pos^offset_of(u);
  for(int lab=1;lab<256;lab++){
    uint32_t cp=base^(uint32_t)lab; if(cp>=N)continue;
    uint32_t cu=U[cp];
    if((cu&0x80000000u)||(cu&0xFF)!=lab)continue;
    int nchars=chars,nremain;
    if(remain>0)nremain=remain-1;
    else{ nchars=chars+1;
      if(lab<0x80)nremain=0;
      else if(lab>=0xE0&&lab<=0xEF)nremain=(lab==0xE0)?0:(lab==0xE1)?1:(lab&0x0F);
      else nremain=1;
    }
    if(nchars>7)continue;
    path[depth]=(uint8_t)lab;
    dfs(cp,depth+1,nchars,nremain);
  }
}
int main(int argc,char**argv){
  int fd=open(argv[1],O_RDONLY); struct stat st; fstat(fd,&st);
  const uint8_t* m=mmap(NULL,st.st_size,PROT_READ,MAP_PRIVATE,fd,0);
  memcpy(&N,m+36,4); int32_t rel; memcpy(&rel,m+40,4);
  U=(const uint32_t*)(m+40+rel);
  out=fopen(argv[2],"wb"); setvbuf(out,NULL,_IOFBF,1<<20);
  dfs(0,0,0,0); fclose(out);
  for(int i=3;i<=7;i++)printf("len%d %llu\n",i,(unsigned long long)cnt[i]);
  return 0;
}
