/**
 * 拼豆 Studio - Cloudflare Worker 反代脚本
 * ------------------------------------------------------------------
 * 作用:给 Vercel 站点套一个 Cloudflare 免费入口,国内直连更稳。
 * 用法:Cloudflare 控制台 -> Workers & Pages -> Create Worker ->
 *       删掉默认代码 -> 粘贴本文件全部内容 -> Deploy。
 * 部署后得到形如 https://xxx.xxx.workers.dev 的地址,用它访问即可。
 *
 * 注意:workers.dev 在国内不是 100% 稳定,但通常比 vercel.app 好很多。
 * ------------------------------------------------------------------
 */

// 你的 Vercel 站点地址(末尾不要带斜杠)
const ORIGIN = 'https://pindou-studio-7v9w.vercel.app'

export default {
  async fetch(request) {
    const reqUrl = new URL(request.url)
    // 把当前访问路径原样拼到 Vercel 地址后面(含 /sb/* 反代、API、静态资源)
    const target = new URL(reqUrl.pathname + reqUrl.search, ORIGIN)

    // 复制请求头,去掉 host(让 Cloudflare 自动用目标域名)
    const headers = new Headers(request.headers)
    headers.delete('host')

    // 转发请求;GET/HEAD 不能带 body
    const upstream = await fetch(target.href, {
      method: request.method,
      headers,
      body: request.method === 'GET' || request.method === 'HEAD' ? undefined : request.body,
      redirect: 'manual',
    })

    // 站点自身有 301/308 跳转规则:把跳回 Vercel 的地址改写成 Worker 地址
    if (upstream.status >= 300 && upstream.status < 400) {
      const location = upstream.headers.get('location')
      if (location) {
        const outHeaders = new Headers(upstream.headers)
        try {
          const loc = new URL(location, target)
          if (loc.origin === ORIGIN) {
            loc.host = reqUrl.host
            loc.protocol = reqUrl.protocol
            outHeaders.set('location', loc.toString())
          }
        } catch (_) {}
        return new Response(upstream.body, {
          status: upstream.status,
          statusText: upstream.statusText,
          headers: outHeaders,
        })
      }
    }

    // 清理压缩相关头:Workers 已自动解压 body,保留会乱码
    const outHeaders = new Headers(upstream.headers)
    outHeaders.delete('content-encoding')
    outHeaders.delete('content-length')

    return new Response(upstream.body, {
      status: upstream.status,
      statusText: upstream.statusText,
      headers: outHeaders,
    })
  },
}
