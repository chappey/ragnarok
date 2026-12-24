package splash

/*
The valknut, three triangles that hold each other, as the picture stones of Gotland show it. Each character has
2 x 2 parts, so it is twice as fine as the text. Below each picture is which triangle a character belongs to.
*/

Art :: struct {
	columns, rows: int,
	marks:         string,
	parts:         string,
}

@(rodata)
g_large := Art {
	columns = 42,
	rows    = 16,
	marks   = `                        ▄▄▖               
                       ▟█▜█▄              
               ▗▄▖   ▗█▛▘ ▝█▙▖            
              ▗█▛█▙ ▟█▛     ▜█▖           
             ▟█▀ ▝█▙▞▘  ▗▄   ▀█▙          
           ▗█▛▘  ▗▖▜█▄ ▄███▖  ▝█▙▖        
          ▄█▛   ▟█▀ ▝▚▟█▘ ▀█▙   ▜█▄       
         ▟█▘  ▗▟█▘  ▗█▛▚▖  ▝█▙▖  ▀█▙      
       ▗█▛▘  ▄█▛   ▟█▀ ▜█▄   ▜█▖  ▝▜█▖    
      ▟█▀   ▟█▘  ▗▟█▘   ▝█▙▖  ▀█▙   ▜█▄   
    ▗▟█▘  ▗█▛▘   █▛       ▜█▖  ▝▜█   ▝█▙  
   ▗█▛    ████████████████▌▀█▙▝██████████ 
  ▟█▀        ▗█▛            ▝█▙▖  ▝█▙     
 ██████████▌▄█▛▄████████████████   ▝▜█▖   
           ▟█▘                       ▜█▄  
         ▗██▙▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄██▙ `,
	parts   = `                        aaa               
                       aaaaa              
               ccc   aaaa aaaa            
              ccccc aaa     aaa           
             ccc cccaa  bb   aaa          
           cccc  aaccc bbbbb  aaaa        
          ccc   aaa ccbbb bbb   aaa       
         ccc  aaaa  bbbcc  bbbb  aaa      
       cccc  aaa   bbb ccc   bbb  aaaa    
      ccc   aaa  bbbb   cccc  bbb   aaa   
    cccc  aaaa   bb       ccc  bbb   aaa  
   ccc    aaaaaaaaaaaaaaaaacccaaaaaaaaaaa 
  ccc        bbb            cccc  bbb     
 cccccccccccbbbccccccccccccccccc   bbbb   
           bbb                       bbb  
         bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb `,
}

@(rodata)
g_small := Art {
	columns = 24,
	rows    = 10,
	marks   = `              ▄▖        
             ▟▀▜▄       
       ▗▟█▖▗█▘  ▀▙      
      ▗▛▘ ▜▙  ▄▄ ▝█▖    
     ▟▛ ▗▟▘▝▚█▘▀▙  ▜▄   
   ▗▟▘ ▗▛▘ ▄▛▐▄ ▝█▖ ▀▙▖ 
  ▄▛▘ ▐█▄▄▄▙▄▄▀▙▗▄█▄▄▟█▖
 ▟▛     ▗▛     ▝█▖ ▝▙▖  
 ▀▀▀▀▀▀▟▛ ▀▀▀▀▀▀▀▘  ▝▜▖ 
      ▝▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▘`,
	parts   = `              aa        
             aaaa       
       ccccaaa  aa      
      ccc cc  bb aaa    
     cc aaacbbbbb  aa   
   ccc aaa bbcc bbb aaa 
  ccc aaaaaaaaccaaaaaaaa
 cc     bb     ccc bbb  
 ccccccbb cccccccc  bbb 
      bbbbbbbbbbbbbbbbbb`,
}
