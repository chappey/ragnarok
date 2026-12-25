import count from './module_count.js'
await new Promise(done => setTimeout(done, 50))
say('last' + count() + new URL(import.meta.url).pathname)
