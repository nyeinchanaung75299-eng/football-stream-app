import {writeFile,rename} from 'node:fs/promises';
import {REPOSITORY_TREE_SOURCES} from '../supabase/functions/_shared/repository_trees.mjs';
const repositories={};
// jbuc50/api1event moved its export to a private repo on 2026-12-15 and the
// source is disabled; do not mirror its now-empty tree.
const sources=[...new Set(REPOSITORY_TREE_SOURCES)];
const transientStatuses=new Set([502,503,504]);
async function fetchTree(repo){
 const url='https://api.github.com/repos/'+repo+'/git/trees/HEAD?recursive=1';
 const headers={Accept:'application/vnd.github+json',...(process.env.GH_TOKEN?{Authorization:'Bearer '+process.env.GH_TOKEN}:{})};
 for(let attempt=0;attempt<2;attempt++){
  try{
   const response=await fetch(url,{headers,signal:AbortSignal.timeout(10000)});
   if(attempt===1||!transientStatuses.has(response.status))return response;
   await response.body?.cancel();
  }catch(error){
   if(attempt===1)throw error;
  }
  await new Promise(resolve=>setTimeout(resolve,350));
 }
 throw Error('GitHub tree unavailable');
}
await Promise.all(sources.map(async repo=>{
 try{
 const response=await fetchTree(repo);
 if(response.status===404){await response.body?.cancel();repositories[repo]={status:404};return;}
 if(!response.ok){const status=response.status;await response.body?.cancel();repositories[repo]={status};return;}
 const data=await response.json();
 if(data.truncated||!Array.isArray(data.tree)||!/^[a-f\d]{40}$/.test(data.sha||'')||data.tree.length>5000)throw Error('Incomplete repository metadata');
 repositories[repo]={sha:data.sha,truncated:false,tree:data.tree.filter(row=>row.type==='blob').map(({path,type,sha,size})=>({path,type,sha,size}))};
 }catch{repositories[repo]={status:503};}
}));
if(!Object.values(repositories).some(entry=>entry.sha))throw Error('No GitHub repository returned a valid tree');
const target=process.argv[2];if(!target)throw Error('Output path required');
await writeFile(target+'.tmp',JSON.stringify({fetched_at:new Date().toISOString(),repositories}));await rename(target+'.tmp',target);
const failures=Object.entries(repositories).filter(([,entry])=>!entry.sha);
console.log('Published metadata for '+(sources.length-failures.length)+' of '+sources.length+' repositories.');
for(const [repository,{status}] of failures)console.warn(repository+': GitHub HTTP '+status);
