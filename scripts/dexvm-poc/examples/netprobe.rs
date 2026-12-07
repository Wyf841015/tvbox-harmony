fn main(){
    let ua="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36";
    match ureq::get("https://www.hjzhencai.top").header("User-Agent",ua).call(){
        Ok(mut r)=>{let n=r.body_mut().read_to_string().map(|s|s.len()).unwrap_or(0);println!("独立测试 OK status={} body={}B",r.status(),n);}
        Err(e)=>println!("独立测试 ERR {:?}",e),
    }
}
