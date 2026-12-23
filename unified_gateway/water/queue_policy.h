#pragma once
namespace Water {
template<class Key,class IsLatest> unsigned evictionCandidate(const Key* keys,unsigned count,const Key& active,IsLatest latest){
 for(unsigned i=0;i<count;++i)if(keys[i]!=active&&!latest(keys[i]))return i;
 return count;
}
}
